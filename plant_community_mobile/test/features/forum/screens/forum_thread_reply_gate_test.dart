// When the thread offers no Reply, it says why (audit F30): a locked or
// closed topic says so, and a signed-out reader gets a way to sign in.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_thread_screen.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';

import '../support/forum_test_support.dart';

const _lockedNotice = 'This thread is locked — new replies are disabled.';

Future<void> _open(
  WidgetTester tester, {
  required bool loggedIn,
  bool locked = false,
  bool isClosed = false,
}) async {
  final api = FakeForumApi()
    ..topicDetail = topicDetail(locked: locked, isClosed: isClosed)
    ..posts = CursorPage(
      items: [
        post(id: 1, body: const [ParagraphBlock('Opening')]),
      ],
    );
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const ForumThreadScreen(topicId: 10),
      ),
      GoRoute(
        path: '/login',
        name: 'login',
        builder: (_, _) => const Scaffold(body: Text('LOGIN PAGE')),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        forumApiProvider.overrideWithValue(api),
        apiServiceProvider.overrideWithValue(
          ApiService(
            baseUrl: 'http://localhost:8000/api/v1',
            authToken: loggedIn ? 'test-jwt' : null,
          ),
        ),
        authServiceProvider.overrideWith(
          () => FakeAuthService(loggedIn: loggedIn),
        ),
        ...liveTestOverrides(FakeLiveConnector()),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('Opening'), findsOneWidget);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('signed out: no Reply, but a Sign in to reply that opens the '
      'sign-in screen', (tester) async {
    await _open(tester, loggedIn: false);

    expect(find.widgetWithText(FloatingActionButton, 'Reply'), findsNothing);
    final signIn = find.text('Sign in to reply');
    expect(signIn, findsOneWidget);

    await tester.tap(signIn);
    await tester.pumpAndSettle();
    expect(find.text('LOGIN PAGE'), findsOneWidget);
    await _close(tester);
  });

  for (final (name, locked, isClosed) in [
    ('locked', true, false),
    ('closed', false, true),
  ]) {
    testWidgets('a $name topic says it is locked instead of offering Reply', (
      tester,
    ) async {
      await _open(tester, loggedIn: true, locked: locked, isClosed: isClosed);

      expect(find.widgetWithText(FloatingActionButton, 'Reply'), findsNothing);
      expect(find.text(_lockedNotice), findsOneWidget);
      expect(find.text('Sign in to reply'), findsNothing);
      await _close(tester);
    });
  }

  testWidgets('locked and signed out: the lock is the reason, not sign-in', (
    tester,
  ) async {
    await _open(tester, loggedIn: false, locked: true);

    expect(find.text(_lockedNotice), findsOneWidget);
    expect(find.text('Sign in to reply'), findsNothing);
    await _close(tester);
  });

  testWidgets('an open topic, signed in: the Reply button and no notice', (
    tester,
  ) async {
    await _open(tester, loggedIn: true);

    expect(find.widgetWithText(FloatingActionButton, 'Reply'), findsOneWidget);
    expect(find.text(_lockedNotice), findsNothing);
    expect(find.text('Sign in to reply'), findsNothing);
    await _close(tester);
  });
}
