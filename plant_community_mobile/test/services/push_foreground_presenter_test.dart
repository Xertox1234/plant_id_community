// Foreground pushes (todo 621): a restrained in-app banner plus a data
// refresh, deduplicated, silent for routine moderation events and while
// signed out, and torn down on disposal and account changes.

import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/providers/shown_event.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/features/scan/scan_job_tracker.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/shared/root_scaffold_messenger.dart';
import 'package:plant_community_mobile/services/push_foreground_presenter.dart';
import 'package:plant_community_mobile/services/push_message_router_service.dart';

import '../features/events/support/event_builders.dart';
import '../features/events/support/fake_events_api.dart';
import '../features/forum/support/forum_test_support.dart';
import '../features/scan/fake_scan_job_tracker.dart';

RemoteMessage _reply({String? id = 'm-1', String? title = 'New reply'}) =>
    RemoteMessage(
      messageId: id,
      data: const {'event': 'reply_added', 'topic_id': '42', 'post_id': '7'},
      notification: RemoteNotification(title: title, body: 'Alex replied'),
    );

class _Harness {
  _Harness() {
    presenter = PushForegroundPresenter(
      messages: controller.stream,
      showBanner: banners.add,
      refresh: (event, data) => refreshes.add(event),
      isSignedIn: () => signedIn,
      open: opened.add,
    );
  }

  final controller = StreamController<RemoteMessage>.broadcast();
  final banners = <ForegroundBanner>[];
  final refreshes = <String?>[];
  final opened = <RemoteMessage>[];
  bool signedIn = true;
  late final PushForegroundPresenter presenter;

  Future<void> send(RemoteMessage message) async {
    controller.add(message);
    await pumpEventQueue();
  }

  Future<void> close() async {
    presenter.dispose();
    await controller.close();
  }
}

void main() {
  late _Harness h;

  setUp(() => h = _Harness());
  tearDown(() => h.close());

  test('a forum push shows one banner and refreshes its data', () async {
    await h.send(_reply());

    expect(h.banners, hasLength(1));
    expect(h.banners.single.title, 'New reply');
    expect(h.banners.single.body, 'Alex replied');
    expect(h.refreshes, ['reply_added']);
  });

  test('View opens what the push is about, as a tray tap would', () async {
    final message = _reply();
    await h.send(message);

    h.banners.single.onView();

    expect(h.opened, [message]);
  });

  test(
    'the same message delivered twice is shown and refreshed once',
    () async {
      await h.send(_reply());
      await h.send(_reply());

      expect(h.banners, hasLength(1));
      expect(h.refreshes, hasLength(1));
    },
  );

  test('a duplicate without a message id is caught by its payload', () async {
    await h.send(_reply(id: null));
    await h.send(_reply(id: null));

    expect(h.banners, hasLength(1));
  });

  test('distinct messages each show', () async {
    await h.send(_reply(id: 'm-1'));
    await h.send(_reply(id: 'm-2'));

    expect(h.banners, hasLength(2));
  });

  test('a moderation decision refreshes silently, with no banner', () async {
    await h.send(
      const RemoteMessage(
        messageId: 'm-3',
        data: {'event': 'moderation_decided', 'status': 'published'},
        notification: RemoteNotification(title: 'Published', body: 'Yours'),
      ),
    );

    expect(h.banners, isEmpty);
    expect(h.refreshes, ['moderation_decided']);
  });

  // A moderator's decision on the member's held post (2026-12-15) comes as
  // its own visible event, unlike the silent moderation_decided resync.
  for (final event in ['post_approved', 'post_rejected']) {
    test('$event shows a banner and refreshes the bell', () async {
      final message = RemoteMessage(
        messageId: 'm-$event',
        data: {'event': event, 'topic_id': '', 'post_id': ''},
        notification: const RemoteNotification(
          title: 'Your post was not approved',
          body: 'A moderator reviewed it and did not publish it',
        ),
      );
      await h.send(message);

      expect(h.banners, hasLength(1));
      expect(h.banners.single.title, 'Your post was not approved');
      expect(h.refreshes, [event]);
    });
  }

  test('a data-only message refreshes silently', () async {
    await h.send(
      const RemoteMessage(messageId: 'm-4', data: {'event': 'topic_created'}),
    );

    expect(h.banners, isEmpty);
    expect(h.refreshes, ['topic_created']);
  });

  test('a care reminder shows its banner', () async {
    await h.send(
      const RemoteMessage(
        messageId: 'm-5',
        data: {'event': careTaskDueEvent, 'count': '1'},
        notification: RemoteNotification(
          title: 'Water the fern',
          body: 'Fern is due for care.',
        ),
      ),
    );

    expect(h.banners.single.title, 'Water the fern');
    expect(h.refreshes, [careTaskDueEvent]);
  });

  test('nothing surfaces while signed out', () async {
    h.signedIn = false;

    await h.send(_reply());

    expect(h.banners, isEmpty);
    expect(h.refreshes, isEmpty);
  });

  test(
    'an account change forgets the ids seen for the previous account',
    () async {
      await h.send(_reply());
      h.presenter.accountChanged();
      await h.send(_reply());

      expect(h.banners, hasLength(2));
    },
  );

  test('dispose stops listening', () async {
    h.presenter.dispose();

    await h.send(_reply());

    expect(h.banners, isEmpty);
    expect(h.controller.hasListener, isFalse);
  });

  test('a refresh that throws still shows the banner', () async {
    final failing = PushForegroundPresenter(
      messages: h.controller.stream,
      showBanner: h.banners.add,
      refresh: (_, _) => throw StateError('provider gone'),
      isSignedIn: () => true,
      open: h.opened.add,
    );
    addTearDown(failing.dispose);
    h.presenter.dispose();

    await h.send(_reply());

    expect(h.banners, hasLength(1));
  });

  test('the remembered ids are bounded', () async {
    for (var i = 0; i <= PushForegroundPresenter.rememberedIds; i++) {
      await h.send(_reply(id: 'id-$i'));
    }
    // id-0 was evicted, so it shows again; the newest is still remembered.
    await h.send(_reply(id: 'id-0'));
    await h.send(_reply(id: 'id-${PushForegroundPresenter.rememberedIds}'));

    expect(h.banners, hasLength(PushForegroundPresenter.rememberedIds + 2));
  });

  group('the provider (wired in MyApp)', () {
    testWidgets('listens to the foreground stream until disposed, and the '
        'banner is a SnackBar with a View action', (tester) async {
      final messages = StreamController<RemoteMessage>.broadcast();
      addTearDown(messages.close);
      final container = ProviderContainer(
        overrides: [
          foregroundMessagesProvider.overrideWithValue(messages.stream),
          authServiceProvider.overrideWith(_SignedIn.new),
        ],
      );
      final messengerKey = GlobalKey<ScaffoldMessengerState>();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            scaffoldMessengerKey: messengerKey,
            home: const Scaffold(body: SizedBox()),
          ),
        ),
      );
      container.read(pushForegroundPresenterProvider);
      expect(messages.hasListener, isTrue);

      // The real banner widget, on a messenger.
      showForegroundBannerSnackBar(
        messengerKey.currentState,
        ForegroundBanner(
          title: 'New reply',
          body: 'Alex replied',
          onView: () {},
        ),
      );
      await tester.pump();
      expect(find.text('New reply'), findsOneWidget);
      expect(find.text('View'), findsOneWidget);

      // Disposal cancels the provider's listener.
      container.dispose();
      await tester.pump();
      expect(messages.hasListener, isFalse);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  _scanPushTest();
  _eventPushTests();
}

class _CountingTracker extends FakeScanJobTracker {
  final pushed = <String>[];

  @override
  Future<void> onPush(String jobId) async => pushed.add(jobId);
}

class _CountingAllowance {
  int reads = 0;
}

void _scanPushTest() {
  testWidgets('scan_job_finished foreground message shows a banner and calls '
      'tracker.onPush', (tester) async {
    final messages = StreamController<RemoteMessage>.broadcast();
    addTearDown(messages.close);
    final allowance = _CountingAllowance();
    final container = ProviderContainer(
      overrides: [
        foregroundMessagesProvider.overrideWithValue(messages.stream),
        authServiceProvider.overrideWith(_SignedIn.new),
        scanJobTrackerProvider.overrideWith(_CountingTracker.new),
        scanAllowanceProvider.overrideWith((ref) async {
          allowance.reads++;
          return null;
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          scaffoldMessengerKey: rootScaffoldMessengerKey,
          home: const Scaffold(body: SizedBox()),
        ),
      ),
    );
    container.read(pushForegroundPresenterProvider);
    final sub = container.listen(scanAllowanceProvider, (_, _) {});
    addTearDown(sub.close);
    await container.read(scanAllowanceProvider.future);
    expect(allowance.reads, 1);

    messages.add(
      RemoteMessage(
        messageId: 'scan-1',
        data: const {
          'event': 'scan_job_finished',
          'job_id': 'job-9',
          'status': 'done',
        },
        notification: RemoteNotification(
          title: 'Your plant check is ready',
          body: 'Tap to see the result',
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    final tracker =
        container.read(scanJobTrackerProvider.notifier) as _CountingTracker;
    expect(tracker.pushed, ['job-9']);
    // The allowance was invalidated and re-read.
    expect(allowance.reads, 2);
    expect(find.text('Your plant check is ready'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });
}

class _SignedIn extends AuthService {
  @override
  AuthState build() => const AuthState(jwtToken: 'jwt');
}

const _saturday = '6f1c2d3e-0000-4000-8000-00000000000a';
const _nextSaturday = '6f1c2d3e-0000-4000-8000-00000000000b';

RemoteMessage _eventPush({
  Object? slug = 'swap',
  String? date = _nextSaturday,
  String id = 'event-1',
}) => RemoteMessage(
  messageId: id,
  data: {
    'type': 'event_notice',
    'event_slug': ?slug,
    'kind': 'cancelled',
    'event_date': ?date,
  },
  notification: const RemoteNotification(
    title: 'Cancelled: Riverside Farmers Market',
    body: 'Sat, Jan 2, 9:00 AM is cancelled.',
  ),
);

/// A signed-in app whose foreground messages come from [send].
class _EventApp {
  _EventApp() {
    api
      ..detailResult = anEvent(upcoming: [aDate(1)])
      ..listResult = CursorPage(items: [aCard(1)]);
    container = ProviderContainer(
      overrides: [
        foregroundMessagesProvider.overrideWithValue(messages.stream),
        authServiceProvider.overrideWith(_SignedIn.new),
        eventsApiProvider.overrideWithValue(api),
        forumApiProvider.overrideWithValue(bell),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(messages.close);
    container.read(pushForegroundPresenterProvider);
  }

  final messages = StreamController<RemoteMessage>.broadcast();
  final api = FakeEventsApi();
  final bell = _BellApi();
  late final ProviderContainer container;

  EventDetailNotifierProvider get detail => eventDetailProvider('swap', '');
  EventsListProvider get list => eventsListProvider(const EventFilters(), '');

  /// As the pages do.
  Future<void> openEvent({String? date}) async {
    container.listen(detail, (_, _) {});
    await container.read(detail.notifier).load(date);
  }

  Future<void> openList() async {
    container
      ..listen(eventsFilterProvider, (_, _) {})
      ..listen(list, (_, _) {});
    await container.read(list.future);
  }

  Future<void> send(RemoteMessage message) async {
    messages.add(message);
    await pumpEventQueue();
  }
}

/// Counts what the forum's bell asks for.
class _BellApi extends FakeForumApi {
  int counts = 0;
  int get feeds => fetchNotificationsCalls.length;

  @override
  Future<int> fetchUnreadNotificationCount() {
    counts++;
    return super.fetchUnreadNotificationCount();
  }
}

void _eventPushTests() {
  group('event notices', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    test('an_event_push_does_not_touch_the_forum_bell', () async {
      final app = _EventApp();
      app.container
        ..listen(unreadNotificationCountProvider(''), (_, _) {})
        ..listen(notificationsFeedProvider(''), (_, _) {});
      await pumpEventQueue();
      expect((app.bell.counts, app.bell.feeds), (1, 1));

      await app.send(_eventPush());
      await app.send(_eventPush(slug: '../x', id: 'event-2'));
      expect((app.bell.counts, app.bell.feeds), (1, 1));

      await app.send(_reply());
      expect((app.bell.counts, app.bell.feeds), (2, 2));
    });

    test('the event is read again at the date on its page', () async {
      final app = _EventApp();
      await app.openEvent(date: _saturday);
      app.container.read(shownEventProvider.notifier).show(app, (
        slug: 'swap',
        date: _saturday,
      ));

      app.api.detailResult = anEvent(upcoming: [aDate(1, attending: 7)]);
      await app.send(_eventPush());

      expect(app.api.callsTo('detail').map((call) => call.args), [
        ['swap', _saturday],
        ['swap', _saturday],
      ]);
      expect(app.container.read(app.detail).value?.nextDate?.attendingCount, 7);
    });

    test('an event behind another page is read at its own last date', () async {
      final app = _EventApp();
      await app.openEvent(date: _saturday);

      await app.send(_eventPush());

      expect(app.api.callsTo('detail').last.args, ['swap', _saturday]);
      expect(app.api.callsTo('detail'), hasLength(2));
    });

    test('an event that was gone is looked for again', () async {
      final app = _EventApp()..api.detailResult = null;
      await app.openEvent();
      expect(app.container.read(app.detail).hasError, isTrue);

      app.api.detailResult = anEvent(upcoming: [aDate(1)]);
      await app.send(_eventPush());

      expect(app.container.read(app.detail).hasError, isFalse);
    });

    test('the list is read again with its rows on screen', () async {
      final app = _EventApp();
      await app.openList();
      final gate = app.api.hold('list');

      await app.send(_eventPush());
      expect(app.api.callsTo('list'), hasLength(2));
      final during = app.container.read(app.list);
      expect(during, isA<AsyncData<PagedList<DateCard>>>());
      expect(during.requireValue.items, hasLength(1));

      app.api.listResult = CursorPage(items: [aCard(1), aCard(2)]);
      gate.complete();
      await pumpEventQueue();
      expect(app.container.read(app.list).requireValue.items, hasLength(2));
    });

    test('nothing is asked for when no page has events', () async {
      final app = _EventApp();
      await app.send(_eventPush());
      expect(app.api.calls, isEmpty);
      expect(app.container.read(eventsFilterProvider.exists), isFalse);
      expect(app.container.read(app.detail.exists), isFalse);
    });

    test('another event on its page is left alone', () async {
      final app = _EventApp();
      await app.openEvent();
      await app.send(_eventPush(slug: 'other'));
      expect(app.api.callsTo('detail'), hasLength(1));
    });

    test('a failed reload is quiet and keeps what is there', () async {
      final app = _EventApp();
      await app.openEvent();
      await app.openList();
      const down = EventFailure(FailureKind.server, 'Down.', status: 500);
      app.api.failures.addAll({'detail': down, 'list': down});

      // An unhandled error would fail this test.
      await app.send(_eventPush());

      expect(app.api.callsTo('detail'), hasLength(2));
      expect(app.api.callsTo('list'), hasLength(2));
      expect(app.container.read(app.detail).hasError, isFalse);
      expect(app.container.read(app.list).hasError, isFalse);
    });

    test('a bad address reloads nothing', () async {
      final app = _EventApp();
      await app.openEvent();
      await app.openList();
      app.api.calls.clear();
      await app.send(_eventPush(slug: '../x'));
      await app.send(_eventPush(slug: null, id: 'event-2'));
      expect(app.api.calls, isEmpty);
    });
  });

  test('an event notice shows its banner', () async {
    final h = _Harness();
    addTearDown(h.close);
    await h.send(_eventPush());
    expect(h.banners.single.title, 'Cancelled: Riverside Farmers Market');
  });
}
