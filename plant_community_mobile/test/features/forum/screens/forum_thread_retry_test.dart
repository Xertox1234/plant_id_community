// Retry on a thread that did not load reads the topic too, if that failed as
// well: its title, event, Bookmark and bell come from it. A topic that did load
// is not read again, which would count as another view.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/events_clock.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/events/widgets/thread_event_card.dart';
import 'package:plant_community_mobile/features/forum/live/live_updates_settings.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_thread_screen.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/services/forum_unlock_store.dart';
import 'package:plant_community_mobile/services/api_service.dart';

import '../../events/support/event_builders.dart';
import '../../events/support/fake_events_api.dart';
import '../support/forum_test_support.dart';

const _title = 'Riverside Farmers Market';
const _failed = 'Could not load this thread.';

/// Opens the thread, whose posts fail, and presses Retry once [topic] can be
/// read. [topicFails] is for its first read.
Future<FakeForumApi> _retry(
  WidgetTester tester,
  ForumTopicDetail topic, {
  required bool topicFails,
}) async {
  // Live updates would read the topic by themselves.
  FlutterSecureStorage.setMockInitialValues({liveUpdatesKey: 'off'});
  final api = FakeForumApi()
    ..topicDetail = topicFails ? null : topic
    ..posts = CursorPage(
      items: [
        post(id: 1, body: const [ParagraphBlock('First post')]),
      ],
    )
    ..throwOnFetchPostsCallNumber = 1;
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      forumApiProvider.overrideWithValue(api),
      eventsApiProvider.overrideWithValue(FakeEventsApi()),
      eventsClockProvider.overrideWithValue(
        () => DateTime.utc(2026, 12, 25, 18),
      ),
      viewerZoneProvider.overrideWith((ref) async => 'America/Edmonton'),
      forumUnlockStoreProvider.overrideWithValue(FakeForumUnlockStore()),
      apiServiceProvider.overrideWithValue(
        ApiService(baseUrl: 'http://localhost:8000/api/v1', authToken: 'a'),
      ),
      signedInViewer('amy'),
      ...liveTestOverrides(FakeLiveConnector()),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.build(Brightness.light, AppDensity.cozy),
        home: const ForumThreadScreen(topicId: 10),
      ),
    ),
  );
  // No socket or toast timer outlives the test.
  addTearDown(container.dispose);
  await tester.pumpAndSettle();
  expect(find.text(_failed), findsOneWidget);
  expect(api.fetchTopicDetailCalls, 1);

  api.topicDetail = topic;
  await tester.tap(find.text('Retry'));
  await tester.pumpAndSettle();
  expect(find.text(_failed), findsNothing);
  expect(find.text('First post'), findsOneWidget);
  return api;
}

void main() {
  for (final hasEvent in [true, false]) {
    final what = hasEvent ? "an event's thread" : 'a thread';
    final topic = topicDetail(
      title: _title,
      event: hasEvent ? aThreadEvent() : null,
    );

    void expectWhole() {
      expect(find.text(_title), findsWidgets);
      expect(
        find.byType(ThreadEventCard),
        hasEvent ? findsOneWidget : findsNothing,
      );
      expect(find.byIcon(LucideIcons.bookmark), findsOneWidget);
      expect(find.byIcon(LucideIcons.bell), findsOneWidget);
    }

    testWidgets('Retry on $what reads its topic too', (tester) async {
      final api = await _retry(tester, topic, topicFails: true);
      expect(api.fetchTopicDetailCalls, 2);
      expectWhole();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Retry on $what counts no second view of a topic that loaded', (
      tester,
    ) async {
      final api = await _retry(tester, topic, topicFails: false);
      expect(api.fetchTopicDetailCalls, 1);
      expectWhole();
      await tester.pumpWidget(const SizedBox());
    });
  }
}
