// careReminderSchedulerProvider: a sign-out cancels this phone's care
// reminders at once, never after the 2 s debounce (final review, slice 3).

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/providers.dart';
import 'package:plant_community_mobile/features/my_plants/reminders/care_reminder_providers.dart';
import 'package:plant_community_mobile/features/my_plants/reminders/care_reminder_scheduler.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/push_registration_service.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

const _fern = '0b6d3f6e-9a51-4b8e-8f43-2f1f6a1c0c11';

class _Uid extends Notifier<String?> {
  @override
  String? build() => 'u1';

  void set(String? uid) => state = uid;
}

final _uidProvider = NotifierProvider<_Uid, String?>(_Uid.new);

class _Push extends PushRegistrationService {
  _Push()
    : super(
        ApiService(baseUrl: 'http://fake.local'),
        installationId: () async => 'install-1',
        platform: 'ios',
      ) {
    status.value = const PushStatus(permission: PushPermission.granted);
  }
}

class _FakeNotifications implements CareNotifications {
  final Map<int, String> scheduled = {};

  @override
  Future<bool> initialize({
    required void Function(String? payload) onTap,
  }) async => true;

  @override
  Future<String?> launchPayload() async => null;

  @override
  Future<List<PendingNotificationRequest>> pending() async => [
    for (final e in scheduled.entries)
      PendingNotificationRequest(e.key, 't', 'b', e.value),
  ];

  @override
  Future<void> cancel(int id) async => scheduled.remove(id);

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required String payload,
    required tz.TZDateTime at,
  }) async => scheduled[id] = payload;
}

class _MemoryLog implements CareReminderLog {
  Set<String> keys = {};

  @override
  Future<Set<String>> load() async => {...keys};

  @override
  Future<void> save(Set<String> next) async => keys = {...next};
}

MyPlant _plant() => MyPlant(
  uuid: _fern,
  commonName: 'Boston fern',
  scientificName: '',
  health: const PlantHealth(
    status: 'healthy',
    label: '',
    source: 'default',
    summary: '',
  ),
  nextTasks: [
    NextTask(
      type: CareType.watering,
      due: DateTime.now().toUtc().add(const Duration(days: 3)),
    ),
  ],
  addedAt: DateTime.utc(2026),
  care: const CareSettings(remindersEnabled: true),
);

(ProviderContainer, _FakeNotifications) _container() {
  final notifications = _FakeNotifications();
  final c = ProviderContainer(
    overrides: [
      pushRegistrationServiceProvider.overrideWithValue(_Push()),
      careNotificationsProvider.overrideWithValue(notifications),
      careReminderLogProvider.overrideWithValue(_MemoryLog()),
      currentUserIdProvider.overrideWith((ref) => ref.watch(_uidProvider)),
      myPlantsProvider.overrideWithValue(
        AsyncData(([_plant()], fromCache: false, hasPending: false)),
      ),
    ],
  );
  addTearDown(c.dispose);
  return (c, notifications);
}

/// Runs microtasks only: no fake time passes.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
}

void main() {
  setUpAll(tzdata.initializeTimeZones);

  testWidgets('a sign-out cancels the reminders at once, not after the '
      'debounce', (tester) async {
    final (c, notifications) = _container();
    final scheduler = c.read(careReminderSchedulerProvider);
    await _flush(tester);
    await tester.pump(CareReminderScheduler.debounce);
    await _flush(tester);
    await scheduler.idle;
    expect(notifications.scheduled, hasLength(1));

    c.read(_uidProvider.notifier).set(null);
    c.read(careReminderSchedulerProvider);
    await _flush(tester);
    await scheduler.idle;
    expect(notifications.scheduled, isEmpty);
  });

  testWidgets('a sign-out inside the debounce drops the pending schedule', (
    tester,
  ) async {
    final (c, notifications) = _container();
    final scheduler = c.read(careReminderSchedulerProvider);
    await _flush(tester);
    // The signed-in schedule is still waiting out its debounce.
    c.read(_uidProvider.notifier).set(null);
    c.read(careReminderSchedulerProvider);
    await _flush(tester);
    await tester.pump(CareReminderScheduler.debounce * 2);
    await _flush(tester);
    await scheduler.idle;
    expect(notifications.scheduled, isEmpty);
  });
}
