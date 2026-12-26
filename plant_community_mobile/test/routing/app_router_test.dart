import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/features/onboarding/onboarding_checklist_service.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_composer_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_conversation_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_conversations_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_notifications_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_search_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_thread_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_topics_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_unlock_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_user_profile_screen.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/services/forum_sync_store.dart';
import 'package:plant_community_mobile/features/garden/services/garden_api_service.dart';
import 'package:plant_community_mobile/features/profile/edit_profile_screen.dart';
import 'package:plant_community_mobile/features/scan/scan_camera.dart';
import 'package:plant_community_mobile/features/scan/scan_screen.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';
import 'package:plant_community_mobile/shared/widgets/canopy_surfaces.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../features/forum/support/forum_test_support.dart';
import '../features/garden/support/garden_test_support.dart';
import '../features/scan/fake_scan_camera.dart';

import '../support/quiet_home.dart';

// TODO: Add Firebase mocking to enable widget tests
// See test/routing/TEST_STATUS.md for details
//
// Recommended solution: Add firebase_auth_mocks package
//
// dev_dependencies:
//   firebase_auth_mocks: ^0.13.0
//
// Then initialize Firebase in setUp():
//   setUp(() => Firebase.initializeApp());

void main() {
  test('eventPath names the event and, when there is one, its date', () {
    expect(eventPath('plant-swap-ab12cd'), '/events/plant-swap-ab12cd');
    expect(
      eventPath('plant-swap-ab12cd', date: 'd2'),
      '/events/plant-swap-ab12cd?date=d2',
    );
    // One path segment and one parameter, whatever they hold.
    final odd = Uri.parse(eventPath('a/b?c', date: 'x&y=z'));
    expect(odd.pathSegments, ['events', 'a/b?c']);
    expect(odd.queryParameters, {'date': 'x&y=z'});
  });

  group('AppRouter Tests', () {
    testWidgets('Initial route should be splash screen', (
      WidgetTester tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
        ],
      );
      addTearDown(container.dispose);

      final router = container.read(appRouterProvider);

      // Screens may be Consumers (HomePage's onboarding card, todo 412), so
      // the router's own container must be in scope.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      // One frame to build the initial route (without settling timers)
      await tester.pump();

      // Initial route should be splash (/)
      expect(router.routerDelegate.currentConfiguration.uri.path, equals('/'));

      // Cancel pending timers by advancing past splash auto-navigation
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('Should navigate to home screen', (WidgetTester tester) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
        ],
      );
      addTearDown(container.dispose);

      final router = container.read(appRouterProvider);

      // Screens may be Consumers (HomePage's onboarding card, todo 412), so
      // the router's own container must be in scope.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      // Navigate to home
      router.go(AppRoutes.home);
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        equals(AppRoutes.home),
      );

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets(
      'forum notifications is auth-only: an anonymous go() lands on login '
      '(audit 2026-09-04 M6)',
      (WidgetTester tester) async {
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockUnauthenticatedAuthNotifier.new,
            ),
          ],
        );
        addTearDown(container.dispose);

        final router = container.read(appRouterProvider);

        // Screens may be Consumers (HomePage's onboarding card, todo 412), so
        // the router's own container must be in scope.
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go(AppRoutes.forumNotifications);
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          equals(AppRoutes.login),
        );

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'the DM inbox and every thread under it are auth-only (todo 339)',
      (WidgetTester tester) async {
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockUnauthenticatedAuthNotifier.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(appRouterProvider, (_, _) {});
        final router = container.read(appRouterProvider);

        // Screens may be Consumers (HomePage's onboarding card, todo 412), so
        // the router's own container must be in scope.
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go(AppRoutes.forumMessages);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          equals(AppRoutes.login),
        );

        // The parameterised thread route is guarded by prefix, not by the
        // exact-path set — a regression here would leak a private thread.
        router.go('${AppRoutes.forumMessages}/bob');
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          equals(AppRoutes.login),
        );

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets('the group compose screen and every group thread are auth-only '
        '(todo 350)', (WidgetTester tester) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(appRouterProvider, (_, _) {});
      final router = container.read(appRouterProvider);

      // Screens may be Consumers (HomePage's onboarding card, todo 412), so
      // the router's own container must be in scope.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      // Both live under the `/forum/groups` prefix guard, not the
      // exact-path set — `new` and a numeric id have to be covered alike.
      router.go(AppRoutes.forumNewGroup);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        equals(AppRoutes.login),
      );

      router.go('${AppRoutes.forumGroups}/12');
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        equals(AppRoutes.login),
      );

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets(
      'forumConversation route builds ForumConversationScreen for the '
      'username in the path (todo 339)',
      (WidgetTester tester) async {
        final api = FakeForumApi()
          ..conversationWith = conversation(id: 7, otherUsername: 'bob')
          ..messages = [directMessage(id: 1, body: 'hello from bob')];
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            forumApiProvider.overrideWithValue(api),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
            // Home (passed through on the way) shows the onboarding card to a
            // signed-in user; without this it fetches over real Dio (todo 412).
            onboardingChecklistServiceProvider.overrideWith(_NoChecklist.new),
          ],
        );
        addTearDown(container.dispose);
        container.listen(appRouterProvider, (_, _) {});
        final router = container.read(appRouterProvider);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go('${AppRoutes.forumMessages}/bob');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.byType(ForumConversationScreen), findsOneWidget);
        expect(api.fetchConversationWithCalls, ['bob']);
        expect(find.text('hello from bob'), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'tapping the forum home inbox icon opens the DM inbox, and tapping a '
      'row opens that thread (todo 339)',
      (WidgetTester tester) async {
        final api = FakeForumApi()
          ..conversations = [
            conversation(
              id: 7,
              otherUsername: 'bob',
              lastMessageBody: 'root rot?',
            ),
          ]
          ..conversationWith = conversation(id: 7, otherUsername: 'bob')
          ..messages = [directMessage(id: 1, body: 'root rot?')];
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            eventsTestOverride(),
            forumApiProvider.overrideWithValue(api),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
            // The inbox watches the account profile to leave the viewer out
            // of group avatar clusters; unfaked it sends a real
            // GET /auth/user/ (todo 486).
            userProfileServiceProvider.overrideWith(
              () => FakeUserProfileService(username: 'tester'),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(appRouterProvider, (_, _) {});
        final router = container.read(appRouterProvider);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go(AppRoutes.forum);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.tap(find.byTooltip('Messages'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(ForumConversationsScreen), findsOneWidget);

        await tester.tap(find.text('bob'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(ForumConversationScreen), findsOneWidget);
        expect(api.fetchConversationWithCalls, ['bob']);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets('Signed-out user is redirected from the camera to login', (
      WidgetTester tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
        ],
      );
      addTearDown(container.dispose);

      final router = container.read(appRouterProvider);

      // Screens may be Consumers (HomePage's onboarding card, todo 412), so
      // the router's own container must be in scope.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      // Navigate to camera
      router.go(AppRoutes.camera);
      // Pump one frame to complete navigation (before splash timer fires at ~1.8s)
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        equals(AppRoutes.login),
      );

      // Drain remaining splash timers
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('Signed-in user reaches the camera', (
      WidgetTester tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(_MockAuthenticatedAuthNotifier.new),
        ],
      );
      addTearDown(container.dispose);

      final router = container.read(appRouterProvider);

      // Screens may be Consumers (HomePage's onboarding card, todo 412), so
      // the router's own container must be in scope.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      // Navigate to camera
      router.go(AppRoutes.camera);
      // Pump one frame to complete navigation (before splash timer fires at ~1.8s)
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        equals(AppRoutes.camera),
      );

      // Drain remaining splash timers
      await tester.pump(const Duration(seconds: 4));
    });

    Future<GoRouter> pumpSignedInCamera(
      WidgetTester tester,
      String location,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(_MockAuthenticatedAuthNotifier.new),
          scanCameraFactoryProvider.overrideWithValue(() => FakeScanCamera()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      router.go(location);
      // Navigation, then the post-frame mode switch, then its rebuild.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return router;
    }

    testWidgets('/camera?mode=identify opens identify mode', (tester) async {
      await pumpSignedInCamera(tester, '${AppRoutes.camera}?mode=identify');

      expect(find.byType(ScanScreen), findsOneWidget);
      expect(find.text('Point at a leaf'), findsOneWidget);
      expect(find.text("Show me what's wrong"), findsNothing);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('/diagnose redirects to the camera in diagnose mode', (
      tester,
    ) async {
      final router = await pumpSignedInCamera(tester, AppRoutes.diagnose);

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        AppRoutes.camera,
      );
      expect(find.byType(ScanScreen), findsOneWidget);
      expect(find.text("Show me what's wrong"), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('/scans/<id> signed out redirects to login', (
      WidgetTester tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
        ],
      );
      addTearDown(container.dispose);

      final router = container.read(appRouterProvider);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go(scanResultPath('job-1'));
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        router.routerDelegate.currentConfiguration.uri.path,
        equals(AppRoutes.login),
      );

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('Should handle invalid route', (WidgetTester tester) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
        ],
      );
      addTearDown(container.dispose);

      final router = container.read(appRouterProvider);

      // Screens may be Consumers (HomePage's onboarding card, todo 412), so
      // the router's own container must be in scope.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      // Navigate to invalid route
      router.go('/this-route-does-not-exist');
      // Pump one frame to unmount SplashScreen (cancelling its timer), then settle
      await tester.pump();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      // Should show error screen
      expect(find.text('Oops! Something went wrong'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('forumBoard route builds ForumTopicsScreen', (tester) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
          forumApiProvider.overrideWithValue(FakeForumApi()),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go('/forum/boards/general', extra: 'General');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ForumTopicsScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('the forumUnlock named route builds ForumUnlockScreen, not '
        'the topic list of its :slug sibling', (tester) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
          forumApiProvider.overrideWithValue(FakeForumApi()),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      expect(
        router.namedLocation(
          'forumUnlock',
          pathParameters: {'slug': 'rare-aroids'},
        ),
        '/forum/boards/rare-aroids/unlock',
      );
      router.goNamed(
        'forumUnlock',
        pathParameters: {'slug': 'rare-aroids'},
        extra: 'Rare aroids',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final screen = tester.widget<ForumUnlockScreen>(
        find.byType(ForumUnlockScreen),
      );
      expect(screen.boardSlug, 'rare-aroids');
      expect(screen.boardTitle, 'Rare aroids');
      expect(find.byType(ForumTopicsScreen), findsNothing);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('forumTopic route builds ForumThreadScreen', (tester) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
          forumApiProvider.overrideWithValue(
            FakeForumApi()..topicDetail = topicDetail(),
          ),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go('/forum/topics/10', extra: 'A topic');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ForumThreadScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a ?postId= query param scrolls the highlighted post into view '
        '(todo 311)', (tester) async {
      // Enough posts that post 6 starts off past the bottom of the
      // viewport — asserting both that post 1 scrolled OUT of view and
      // that post 6 scrolled IN is stronger evidence of an actual scroll
      // than just checking post 6 is present (which could otherwise be
      // vacuously true if it happened to already be on screen).
      final posts = [
        for (var i = 1; i <= 6; i++)
          post(id: i, body: [ParagraphBlock('Post $i body')]),
      ];
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
          forumApiProvider.overrideWithValue(
            FakeForumApi()
              ..topicDetail = topicDetail()
              ..posts = CursorPage(items: posts),
          ),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go('/forum/topics/10?postId=6', extra: 'A topic');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Post-frame callback: one more pump for it to run and the scroll
      // animation to settle.
      await tester.pumpAndSettle();

      expect(find.textContaining('Post 6 body'), findsOneWidget);
      expect(find.textContaining('Post 1 body'), findsNothing);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets(
      'post-highlight scroll is a documented no-op for a post outside the '
      'initial viewport (todo 311 follow-up)',
      (tester) async {
        // 25 posts is enough that the last one is well past both the
        // viewport and ListView.separated's ~250px cache extent, so its
        // itemBuilder — and therefore its GlobalKey attachment — never
        // runs on the first frame. Unlike the 6-post test above (where the
        // target genuinely scrolls into view), this proves the mechanism's
        // documented limitation: the target text must stay ABSENT even
        // after settling. If the scroll mechanism were somehow reworked to
        // reach off-screen posts (out of scope here), this assertion would
        // start failing — it is not vacuous.
        final posts = [
          for (var i = 1; i <= 25; i++)
            post(id: i, body: [ParagraphBlock('Post $i body')]),
        ];
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockUnauthenticatedAuthNotifier.new,
            ),
            forumApiProvider.overrideWithValue(
              FakeForumApi()
                ..topicDetail = topicDetail()
                ..posts = CursorPage(items: posts),
            ),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
          ],
        );
        addTearDown(container.dispose);
        final router = container.read(appRouterProvider);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go('/forum/topics/10?postId=25', extra: 'A topic');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        // Post-frame callback: one more settle for the (no-op) scroll
        // attempt to run.
        await tester.pumpAndSettle();

        // Lands cleanly on the topic screen — no crash, no uncaught error —
        // even though the highlighted post was never built.
        expect(tester.takeException(), isNull);
        expect(find.byType(ForumThreadScreen), findsOneWidget);
        // The thread did render (an early post is visible)...
        expect(find.textContaining('Post 1 body'), findsOneWidget);
        // ...but the off-screen highlight target was never reached.
        expect(find.textContaining('Post 25 body'), findsNothing);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets('forumCompose route builds ForumComposerScreen with args', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
          forumApiProvider.overrideWithValue(FakeForumApi()),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go(
        '/forum/compose',
        extra: const ForumComposeArgs.reply(topicId: 10),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ForumComposerScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets(
      'posting a reply on a multi-page thread makes it visible without a '
      'manual refresh',
      (tester) async {
        // Todo 291: a new reply is oldest-first-ordered onto the LAST cursor
        // page. Page 1's opening post is the only one build() ever fetches;
        // page 2's post ("Page two reply") must appear after the FAB → compose
        // → post round trip, with no manual refresh action from the test.
        final page1 = CursorPage(
          items: [
            post(id: 1, body: const [ParagraphBlock('Opening post')]),
          ],
          next: 'https://api/forum/topics/10/posts/?cursor=p2',
        );
        final page2 = CursorPage(
          items: [
            post(id: 2, body: const [ParagraphBlock('Page two reply')]),
          ],
        );
        final api = FakeForumApi()
          ..topicDetail = topicDetail()
          ..postPages = [page1, page2];

        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            forumApiProvider.overrideWithValue(api),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
          ],
        );
        addTearDown(container.dispose);
        final router = container.read(appRouterProvider);
        // appRouterProvider is autoDispose (production keeps it alive via
        // ref.watch in main.dart). A bare container.read has no persistent
        // subscription, so Riverpod can dispose it between pump cycles —
        // then a SECOND navigation's redirect callback (which reads
        // authServiceProvider through the disposed Ref) throws
        // "Cannot use the Ref of appRouterProvider after it has been
        // disposed", silently landing on the router's error screen. This
        // test is the first in the file to navigate twice, which is what
        // exposes it. container.listen keeps it alive, matching main.dart's
        // ref.watch.
        container.listen(appRouterProvider, (_, _) {});
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go('/forum/topics/10', extra: 'A topic');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // Page 2's reply is not visible yet — build() only fetched page 1.
        expect(find.textContaining('Page two reply'), findsNothing);

        await tester.tap(find.widgetWithText(FloatingActionButton, 'Reply'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.enterText(find.byType(TextField), 'my reply');
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Post'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // Back on the thread screen: the reply — which lives on page 2 — is
        // now visible with no manual refresh action from this test.
        expect(find.textContaining('Page two reply'), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'editing a post updates it in place without a manual refresh (todo 292)',
      (tester) async {
        final api = FakeForumApi()
          ..topicDetail = topicDetail()
          ..posts = CursorPage(
            items: [
              post(
                id: 1,
                body: const [ParagraphBlock('Original body')],
                canEdit: true,
              ),
            ],
          );

        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            forumApiProvider.overrideWithValue(api),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
          ],
        );
        addTearDown(container.dispose);
        // See the reply round-trip test above for why this listen is needed:
        // appRouterProvider is autoDispose and this test navigates twice.
        container.listen(appRouterProvider, (_, _) {});
        final router = container.read(appRouterProvider);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go('/forum/topics/10', extra: 'A topic');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.textContaining('Original body'), findsOneWidget);

        await tester.tap(find.byIcon(LucideIcons.ellipsisVertical));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Edit'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // Composer opened pre-filled from the existing body.
        expect(find.text('Original body'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'Edited body');
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // Back on the thread screen: the edit is visible with no manual
        // refresh action from this test (TopicPosts.applyEditedPost).
        expect(find.textContaining('Edited body'), findsOneWidget);
        expect(find.textContaining('Original body'), findsNothing);
        expect(api.editPostKeys, hasLength(1));

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets(
      'tapping Done on a pending edit does not throw (code review — '
      'the edit route is pushed as <ForumPost>, not <bool> like reply/topic)',
      (tester) async {
        final api = FakeForumApi()
          ..topicDetail = topicDetail()
          ..posts = CursorPage(
            items: [
              post(
                id: 1,
                body: const [ParagraphBlock('Original body')],
                canEdit: true,
              ),
            ],
          )
          ..editStatus = ForumModerationStatus.pending;

        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            forumApiProvider.overrideWithValue(api),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
          ],
        );
        addTearDown(container.dispose);
        container.listen(appRouterProvider, (_, _) {});
        final router = container.read(appRouterProvider);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go('/forum/topics/10', extra: 'A topic');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.tap(find.byIcon(LucideIcons.ellipsisVertical));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Edit'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.enterText(find.byType(TextField), 'Edited body');
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(find.textContaining('awaiting moderation'), findsOneWidget);

        // The regression: popping this route used to always pop `false` (a
        // bool), which throws when the route was pushed as <ForumPost>
        // (edit) rather than <bool> (reply/topic). Must complete cleanly —
        // no uncaught exception — and land back on the thread screen with
        // the pre-edit body still showing (a pending edit never applies
        // locally; only the moderation-approved version does).
        await tester.tap(find.widgetWithText(FilledButton, 'Done'));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(ForumThreadScreen), findsOneWidget);
        expect(find.textContaining('Original body'), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets('tapping the forum home bell opens notifications', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(_MockAuthenticatedAuthNotifier.new),
          eventsTestOverride(),
          forumApiProvider.overrideWithValue(FakeForumApi()),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go(AppRoutes.forum);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.byIcon(LucideIcons.bell));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ForumNotificationsScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('tapping the forum home search icon opens search (todo 295)', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(_MockAuthenticatedAuthNotifier.new),
          eventsTestOverride(),
          forumApiProvider.overrideWithValue(FakeForumApi()),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go(AppRoutes.forum);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.byIcon(LucideIcons.search));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ForumSearchScreen), findsOneWidget);
    });

    testWidgets('forumNotifications route builds ForumNotificationsScreen', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(_MockAuthenticatedAuthNotifier.new),
          forumApiProvider.overrideWithValue(FakeForumApi()),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go('/forum/notifications');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ForumNotificationsScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets(
      'tapping a notification marks it read and opens its topic (todo 293)',
      (tester) async {
        final api = FakeForumApi()
          ..notifications = [notification(id: 1, topicId: 10)]
          ..topicDetail = topicDetail(id: 10)
          ..unreadCount = 1;
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            forumApiProvider.overrideWithValue(api),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
          ],
        );
        addTearDown(container.dispose);
        final router = container.read(appRouterProvider);
        // See the "posting a reply" test above for why this listen is needed
        // on any test that navigates more than once.
        container.listen(appRouterProvider, (_, _) {});
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go('/forum/notifications');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.tap(find.byType(CanopyCard));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.byType(ForumThreadScreen), findsOneWidget);
        expect(api.markReadCalls, [
          [1],
        ]);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets('tapping a notification with a post_id passes it through as '
        'highlightPostId (todo 311)', (tester) async {
      final api = FakeForumApi()
        ..notifications = [notification(id: 1, topicId: 10, postId: 2)]
        ..topicDetail = topicDetail(id: 10)
        ..unreadCount = 1;
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(_MockAuthenticatedAuthNotifier.new),
          forumApiProvider.overrideWithValue(api),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go('/forum/notifications');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.byType(CanopyCard));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ForumThreadScreen), findsOneWidget);
      expect(
        tester
            .widget<ForumThreadScreen>(find.byType(ForumThreadScreen))
            .highlightPostId,
        2,
      );

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets(
      'a failed mark-read does not block opening the topic (todo 293)',
      (tester) async {
        final api = FakeForumApi()
          ..notifications = [notification(id: 1, topicId: 10)]
          ..topicDetail = topicDetail(id: 10)
          ..failMarkReadWith = ApiException('network error', statusCode: 500);
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            forumApiProvider.overrideWithValue(api),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
          ],
        );
        addTearDown(container.dispose);
        final router = container.read(appRouterProvider);
        container.listen(appRouterProvider, (_, _) {});
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        router.go('/forum/notifications');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        await tester.tap(find.byType(CanopyCard));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // The tap's primary action — opening the topic — must not be
        // sacrificed to a failed best-effort mark-read.
        expect(find.byType(ForumThreadScreen), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets('tapping a post author opens their public profile (todo 317)', (
      tester,
    ) async {
      // Closes the AC #2 verification gap: unit-level tests prove
      // onAuthorTap fires, and screen-level tests prove
      // ForumUserProfileScreen renders given a username, but nothing taps
      // a real author through a real GoRouter and confirms it actually
      // lands on the profile screen. A typo in any of the 3 duplicated
      // 'forumUserProfile' route-name string literals (this route's
      // registration in app_router.dart, or either pushNamed call site in
      // forum_thread_screen.dart/forum_topics_screen.dart) would crash
      // this test.
      final api = FakeForumApi()
        ..topicDetail = topicDetail()
        ..posts = CursorPage(
          items: [post(authorOverride: author(username: 'alice'))],
        )
        ..profile = profile(username: 'alice');
      final container = ProviderContainer(
        overrides: [
          ...quietHomeOverrides,
          authServiceProvider.overrideWith(
            _MockUnauthenticatedAuthNotifier.new,
          ),
          forumApiProvider.overrideWithValue(api),
          forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      // See the "posting a reply" test above for why this listen is
      // needed: appRouterProvider is autoDispose and this test navigates
      // twice.
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );

      router.go('/forum/topics/10', extra: 'A topic');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.text('alice'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ForumUserProfileScreen), findsOneWidget);
      // Proves the actual argument (not just A username) reached the API
      // layer for the profile that was actually opened.
      expect(api.fetchProfileCalls, ['alice']);

      await tester.pump(const Duration(seconds: 4));
    });

    group('Authentication Guard Tests', () {
      testWidgets(
        'Should redirect unauthenticated user to login when accessing protected route',
        (WidgetTester tester) async {
          // Create container with unauthenticated state
          final container = ProviderContainer(
            overrides: [
              ...quietHomeOverrides,
              authServiceProvider.overrideWith(
                _MockUnauthenticatedAuthNotifier.new,
              ),
            ],
          );
          addTearDown(container.dispose);

          final router = container.read(appRouterProvider);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );

          // Try to navigate to a protected route.
          //
          // This used to assert on AppRoutes.profile. It no longer can:
          // /profile is a shell branch root, and redirecting out of a branch
          // root desyncs StatefulShellRoute's branch index, so ProfileScreen
          // gates itself instead (todo 384). Re-pointed at bookmarks rather
          // than deleted -- the redirect still guards five routes and dropping
          // the only test of it would leave that unguarded.
          router.go(AppRoutes.forumBookmarks);
          await tester.pump(const Duration(milliseconds: 100));

          // Should be redirected to login
          expect(
            router.routerDelegate.currentConfiguration.uri.path,
            equals(AppRoutes.login),
          );

          await tester.pump(const Duration(seconds: 4));
        },
      );

      testWidgets(
        'my forum photos redirects a signed-out user to login (todo 374)',
        (WidgetTester tester) async {
          // Top-level route, outside the shell, so it is guarded by the
          // exact-path set rather than a forum-branch prefix.
          final container = ProviderContainer(
            overrides: [
              ...quietHomeOverrides,
              authServiceProvider.overrideWith(
                _MockUnauthenticatedAuthNotifier.new,
              ),
            ],
          );
          addTearDown(container.dispose);

          final router = container.read(appRouterProvider);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );

          router.go(AppRoutes.forumMyImages);
          await tester.pump(const Duration(milliseconds: 100));

          expect(
            router.routerDelegate.currentConfiguration.uri.path,
            equals(AppRoutes.login),
          );

          await tester.pump(const Duration(seconds: 4));
        },
      );

      testWidgets(
        'the profile tab is reachable signed out and gates itself (todo 384)',
        (WidgetTester tester) async {
          final container = ProviderContainer(
            overrides: [
              ...quietHomeOverrides,
              authServiceProvider.overrideWith(
                _MockUnauthenticatedAuthNotifier.new,
              ),
            ],
          );
          addTearDown(container.dispose);
          container.listen(appRouterProvider, (_, _) {});
          final router = container.read(appRouterProvider);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );

          // A signed-out user must be able to OPEN the profile tab -- it is
          // the only entry point to sign-in. Bouncing them to /login from the
          // tab itself is what this asserts against.
          router.go(AppRoutes.profile);
          await tester.pump(const Duration(milliseconds: 100));

          expect(
            router.routerDelegate.currentConfiguration.uri.path,
            equals(AppRoutes.profile),
            reason:
                'signed-out users must reach the profile tab, not bounce '
                'to /login; ProfileScreen renders the sign-in CTA itself',
          );

          await tester.pump(const Duration(seconds: 4));
        },
      );

      testWidgets(
        'edit profile redirects a signed-out user to login (todo 455)',
        (WidgetTester tester) async {
          final container = ProviderContainer(
            overrides: [
              ...quietHomeOverrides,
              authServiceProvider.overrideWith(
                _MockUnauthenticatedAuthNotifier.new,
              ),
            ],
          );
          addTearDown(container.dispose);

          final router = container.read(appRouterProvider);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );

          router.go(AppRoutes.editProfile);
          await tester.pump(const Duration(milliseconds: 100));

          expect(
            router.routerDelegate.currentConfiguration.uri.path,
            equals(AppRoutes.login),
          );

          await tester.pump(const Duration(seconds: 4));
        },
      );

      testWidgets(
        'edit profile builds EditProfileScreen for a signed-in user (todo 455)',
        (WidgetTester tester) async {
          final container = ProviderContainer(
            overrides: [
              ...quietHomeOverrides,
              authServiceProvider.overrideWith(
                _MockAuthenticatedAuthNotifier.new,
              ),
              userProfileServiceProvider.overrideWith(
                () => FakeUserProfileService(username: 'tester'),
              ),
            ],
          );
          addTearDown(container.dispose);

          final router = container.read(appRouterProvider);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );

          router.go(AppRoutes.editProfile);
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump(const Duration(milliseconds: 400));

          expect(
            router.routerDelegate.currentConfiguration.uri.path,
            equals(AppRoutes.editProfile),
          );
          expect(find.byType(EditProfileScreen), findsOneWidget);

          await tester.pump(const Duration(seconds: 4));
        },
      );

      testWidgets('Should allow authenticated user to access protected route', (
        WidgetTester tester,
      ) async {
        // Create container with authenticated state
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            // /garden was a placeholder; it is the real care schedule now
            // (todo 386) and fetches on mount, so fake its API.
            gardenApiProvider.overrideWithValue(FakeGardenApi()),
          ],
        );
        addTearDown(container.dispose);

        final router = container.read(appRouterProvider);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        // Navigate to a protected route. Use /garden (its API is faked
        // above) rather than /profile — ProfileScreen performs network I/O
        // on mount, which a pure routing test should not exercise.
        router.go(AppRoutes.garden);
        await tester.pump(const Duration(milliseconds: 100));

        // The auth guard should allow an authenticated user through.
        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          equals(AppRoutes.garden),
        );

        // Drain the SplashScreen's pending timer (initial route) so it does
        // not outlive the widget tree.
        await tester.pump(const Duration(seconds: 4));
      });

      testWidgets('Should redirect authenticated user away from login screen', (
        WidgetTester tester,
      ) async {
        // Create container with authenticated state
        final container = ProviderContainer(
          overrides: [
            ...quietHomeOverrides,
            authServiceProvider.overrideWith(
              _MockAuthenticatedAuthNotifier.new,
            ),
            // The redirect now lands on /profile, which mounts ProfileScreen,
            // which auto-fetches GET /auth/user/ in build(). Unfaked it hits
            // the network and Riverpod 3.x reschedules the failed fetch on a
            // backoff timer forever, so the test fails on a pending timer
            // rather than on its own assertion.
            userProfileServiceProvider.overrideWith(
              () => FakeUserProfileService(username: 'tester'),
            ),
            // ProfileScreen also mounts the forum notification settings card
            // (todo 620), which fetches /forum/me/profile/ in initState.
            forumApiProvider.overrideWithValue(FakeForumApi()),
          ],
        );
        addTearDown(container.dispose);

        final router = container.read(appRouterProvider);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );

        // Try to navigate to login while authenticated
        router.go(AppRoutes.login);
        await tester.pump(const Duration(milliseconds: 100));

        // Should be redirected to the profile tab (not home): a user who is
        // already signed in and lands on /login is sent where being signed in
        // is visible. Kept in step with dismissAfterAuth deliberately.
        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          equals(AppRoutes.profile),
        );

        await tester.pump(const Duration(seconds: 4));
      });
    });
  });
}

// ============================================
// MOCK AUTH SERVICES FOR TESTING
// ============================================
//
// These mocks extend AuthService and override the firebaseAuth getter to avoid
// triggering Firebase.initializeApp() at construction time.

class _MockFirebaseAuth extends Fake implements FirebaseAuth {
  @override
  User? get currentUser => null;

  @override
  Stream<User?> authStateChanges() => const Stream.empty();
}

class _MockUnauthenticatedAuthNotifier extends AuthService {
  @override
  FirebaseAuth get firebaseAuth => _MockFirebaseAuth();

  @override
  AuthState build() {
    return const AuthState(
      firebaseUser: null,
      jwtToken: null,
      isLoading: false,
    );
  }
}

class _MockAuthenticatedAuthNotifier extends AuthService {
  @override
  FirebaseAuth get firebaseAuth => _MockFirebaseAuth();

  @override
  AuthState build() {
    return const AuthState(
      firebaseUser: null,
      jwtToken: 'mock-jwt-token',
      isLoading: false,
    );
  }
}

/// No onboarding checklist, without touching the network (todo 412).
class _NoChecklist extends OnboardingChecklistService {
  @override
  Future<OnboardingChecklist?> build() async => null;
}
