// An event's thread in a password forum is told only to a member who sends the
// forum's unlock. On a cold start (a link, a push) the event is read before
// anything of the forum is, so that read waits for the stored unlocks itself.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/forum/services/forum_unlock_store.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';

import '../forum/support/forum_test_support.dart';
import 'support/event_builders.dart';
import 'support/fake_events_api.dart';
import 'support/form_app.dart';
import 'support/host_market.dart';

const _path = '/events/$formSlug';
const _row = 'Talk about it in the forum';
const _title = 'Riverside Farmers Market';

/// Tells of the thread only if the forum's unlock is sent.
class _Server extends FakeEventsApi {
  late final ApiService phone;

  /// The unlocks that each read of the event was sent with.
  final List<List<String>> sent = [];

  @override
  Future<EventDetail> detail(String slug, {String? date}) {
    final unlocks = [...phone.forumUnlockTokens];
    sent.add(unlocks);
    detailResult = market(
      discussion: unlocks.contains('t3') ? aThread(DiscussionState.open) : null,
    );
    return super.detail(slug, date: date);
  }
}

class _ColdStart {
  _ColdStart({
    String? viewer = 'amy',
    ForumUnlocks? stored = const ForumUnlocks(uid: 'amy', tokens: {3: 't3'}),
  }) : store = FakeForumUnlockStore(stored) {
    FlutterSecureStorage.setMockInitialValues({});
    app = FormApp(
      api: server,
      unlocks: store,
      auth: FakeAuthService(
        loggedIn: false,
        initial: viewer == null ? const AuthState() : signedInAs(viewer),
      ),
    );
    server.phone = app.container.read(apiServiceProvider);
  }

  final server = _Server();
  final FakeForumUnlockStore store;
  late final FormApp app;

  ProviderContainer get container => app.container;
}

void main() {
  testWidgets('opened first, an event waits for the unlocks and shows its '
      'thread', (tester) async {
    final start = _ColdStart()..store.loadGate = Completer<void>();
    await pumpTab(tester, start.app, _path, height: 2400);
    expect(start.server.sent, isEmpty);

    start.store.loadGate!.complete();
    await settle(tester);
    expect(start.server.sent, [
      ['t3'],
    ]);
    expect(find.text(_row), findsOneWidget);
  });

  testWidgets('unlocks that fail to load still open the event', (tester) async {
    final start = _ColdStart()..store.loadError = StateError('broken');
    await pumpTab(tester, start.app, _path, height: 2400);
    expect(start.store.loadCalls, greaterThan(0));
    expect(start.server.sent, [isEmpty]);
    expect(find.text(_title), findsWidgets);
    expect(find.text(_row), findsNothing);
  });

  testWidgets('no unlocks still open the event', (tester) async {
    final start = _ColdStart(stored: null);
    await pumpTab(tester, start.app, _path, height: 2400);
    expect(start.store.loadCalls, greaterThan(0));
    expect(start.server.sent, [isEmpty]);
    expect(find.text(_title), findsWidgets);
  });

  testWidgets('signed out, an event neither waits nor looks for unlocks', (
    tester,
  ) async {
    final start = _ColdStart(viewer: null)..store.loadGate = Completer<void>();
    await pumpTab(tester, start.app, _path, height: 2400);
    expect(start.store.loadCalls, 0);
    expect(start.server.sent, [isEmpty]);
    expect(find.text(_title), findsWidgets);
  });

  group('while the unlocks load', () {
    final page = eventDetailProvider(formSlug, 'amy');

    test('the form that edits the event waits too', () async {
      final start = _ColdStart()..store.loadGate = Completer<void>();
      final read = start.container.read(freshEventProvider)(formSlug, 'amy');
      await pumpEventQueue();
      expect(start.server.sent, isEmpty);

      start.store.loadGate!.complete();
      expect((await read).discussion?.state, DiscussionState.open);
    });

    test('a date chosen goes with the one request', () async {
      final start = _ColdStart()..store.loadGate = Completer<void>();
      start.container.listen(page, (_, _) {});
      await pumpEventQueue();
      final load = start.container.read(page.notifier).load('r2');
      await pumpEventQueue();

      start.store.loadGate!.complete();
      await load;
      expect(start.server.callsTo('detail').map((call) => call.args), [
        [formSlug, 'r2'],
      ]);
    });

    test('a change is older than the answer', () async {
      final start = _ColdStart()..store.loadGate = Completer<void>();
      start.container.listen(page, (_, _) {});
      await pumpEventQueue();
      start.container
          .read(eventChangesProvider.notifier)
          .add(EventReplaced(aHostedEvent(title: 'Before')));

      start.store.loadGate!.complete();
      await pumpEventQueue();
      expect(start.container.read(page).requireValue.title, _title);
    });

    test('a page can close', () async {
      final start = _ColdStart()..store.loadGate = Completer<void>();
      final open = start.container.listen(page, (_, _) {});
      await pumpEventQueue();
      open.close();
      await pumpEventQueue();
      expect(start.container.read(page.exists), isFalse);

      start.store.loadGate!.complete();
      await pumpEventQueue();
    });
  });
}
