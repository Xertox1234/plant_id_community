import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/reminders/care_reminder_scheduler.dart';
import 'package:plant_community_mobile/services/push_registration_service.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

const _fern = '0b6d3f6e-9a51-4b8e-8f43-2f1f6a1c0c11';
const _ivy = '7c1e2a44-5d3b-4f0a-9e8e-3b9d2c6f7a22';

late tz.Location _edmonton;

/// A local wall time in the test zone, as the UTC instant the mirror holds.
DateTime _at(int y, int m, int d, [int h = 0, int min = 0]) =>
    tz.TZDateTime(_edmonton, y, m, d, h, min).toUtc();

MyPlant _plant(
  String uuid,
  String name, {
  List<NextTask> tasks = const [],
  bool reminders = true,
}) => MyPlant(
  uuid: uuid,
  commonName: name,
  scientificName: '',
  health: const PlantHealth(
    status: 'healthy',
    label: '',
    source: 'default',
    summary: '',
  ),
  nextTasks: tasks,
  addedAt: DateTime.utc(2026),
  care: CareSettings(remindersEnabled: reminders),
);

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    _edmonton = tz.getLocation('America/Edmonton');
  });

  late _FakeNotifications notifications;
  late _MemoryLog log;
  late ValueNotifier<PushStatus> status;
  late DateTime now;
  late CareReminderScheduler scheduler;

  CareReminderScheduler build({bool granted = true}) => CareReminderScheduler(
    notifications: notifications,
    log: log,
    pushStatus: status
      ..value = PushStatus(
        permission: granted ? PushPermission.granted : PushPermission.denied,
      ),
    clock: () => now,
    location: () => _edmonton,
  );

  setUp(() async {
    notifications = _FakeNotifications();
    log = _MemoryLog();
    status = ValueNotifier(const PushStatus());
    // 2026-12-19 08:00 in Edmonton.
    now = _at(2026, 12, 19, 8);
    scheduler = build();
    await scheduler.start(onTap: (_) {});
  });

  tearDown(() => scheduler.dispose());

  test('schedules_one_per_plant_task_at_9am_local', () async {
    await scheduler.sync([
      _plant(
        _fern,
        'Boston fern',
        tasks: [
          NextTask(type: CareType.watering, due: _at(2026, 12, 21, 15)),
          NextTask(type: CareType.fertilizing, due: _at(2026, 12, 30, 2)),
        ],
      ),
      _plant(
        _ivy,
        'Ivy',
        tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 19, 18))],
      ),
    ]);

    final byId = notifications.scheduled;
    expect(byId, hasLength(3));
    final fernWater = byId[careReminderId(_fern, CareType.watering)]!;
    expect(fernWater.title, 'Time to water Boston fern');
    expect(fernWater.body, 'Tap to log it.');
    expect(fernWater.payload, '/my-plants/$_fern');
    expect(fernWater.at, tz.TZDateTime(_edmonton, 2026, 12, 21, 9));
    final fernFeed = byId[careReminderId(_fern, CareType.fertilizing)]!;
    expect(fernFeed.title, 'Time to fertilize Boston fern');
    expect(fernFeed.at, tz.TZDateTime(_edmonton, 2026, 12, 30, 9));
    // Due later today, before 09:00 has passed: today's 09:00.
    final ivy = byId[careReminderId(_ivy, CareType.watering)]!;
    expect(ivy.at, tz.TZDateTime(_edmonton, 2026, 12, 19, 9));
  });

  test('due today after 09:00 fires in a minute, once', () async {
    now = _at(2026, 12, 19, 10, 30);
    final plants = [
      _plant(
        _ivy,
        'Ivy',
        tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 19, 18))],
      ),
    ];
    await scheduler.sync(plants);
    final id = careReminderId(_ivy, CareType.watering);
    expect(
      notifications.scheduled[id]!.at,
      tz.TZDateTime(_edmonton, 2026, 12, 19, 10, 31),
    );

    // It fires; a later sync the same day must not schedule it again.
    notifications.fire(id);
    now = _at(2026, 12, 19, 11);
    await scheduler.sync(plants);
    expect(notifications.scheduled, isEmpty);
    expect(notifications.scheduleCalls, 1);
  });

  test('a 09:00 that fired while the app was closed is not repeated', () async {
    final plants = [
      _plant(
        _ivy,
        'Ivy',
        tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 20, 18))],
      ),
    ];
    await scheduler.sync(plants); // the day before: tomorrow 09:00
    final id = careReminderId(_ivy, CareType.watering);
    notifications.fire(id);
    scheduler.dispose();

    // The next morning, after 09:00, a fresh process.
    now = _at(2026, 12, 20, 9, 30);
    scheduler = build();
    await scheduler.start(onTap: (_) {});
    await scheduler.sync(plants);
    expect(notifications.scheduled, isEmpty);
    expect(notifications.scheduleCalls, 1);
  });

  test('overdue task is not scheduled', () async {
    await scheduler.sync([
      _plant(
        _ivy,
        'Ivy',
        tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 17, 9))],
      ),
    ]);
    expect(notifications.scheduled, isEmpty);
  });

  test('removed_plant_notification_cancelled', () async {
    final fern = _plant(
      _fern,
      'Boston fern',
      tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 21))],
    );
    final ivy = _plant(
      _ivy,
      'Ivy',
      tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 22))],
    );
    await scheduler.sync([fern, ivy]);
    expect(notifications.scheduled, hasLength(2));

    // Someone else's notification: never touched.
    notifications.scheduled[42] = _Scheduled(
      42,
      'Other',
      'other',
      '/forum/1',
      tz.TZDateTime(_edmonton, 2026, 12, 25),
    );

    await scheduler.sync([fern]);
    expect(
      notifications.scheduled.keys,
      unorderedEquals([careReminderId(_fern, CareType.watering), 42]),
    );
    expect(notifications.cancelled, [careReminderId(_ivy, CareType.watering)]);
  });

  test('removed plant is cancelled after a restart (stable ids)', () async {
    final ivy = _plant(
      _ivy,
      'Ivy',
      tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 22))],
    );
    await scheduler.sync([ivy]);
    scheduler.dispose();

    // A new process: only the OS's pending list survives.
    scheduler = build();
    await scheduler.start(onTap: (_) {});
    await scheduler.sync([]);
    expect(notifications.scheduled, isEmpty);
  });

  test('awaiting_server_task_not_scheduled', () async {
    await scheduler.sync([
      _plant(
        _fern,
        'Boston fern',
        tasks: [
          NextTask(
            type: CareType.watering,
            due: _at(2026, 12, 21),
            awaitingServer: true,
          ),
          NextTask(type: CareType.fertilizing, due: _at(2026, 12, 30)),
        ],
      ),
    ]);
    expect(notifications.scheduled.keys, [
      careReminderId(_fern, CareType.fertilizing),
    ]);
  });

  test('reminders_disabled_plant_not_scheduled', () async {
    await scheduler.sync([
      _plant(
        _fern,
        'Boston fern',
        reminders: false,
        tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 21))],
      ),
    ]);
    expect(notifications.scheduled, isEmpty);
  });

  test('enabled only with permission granted and the plugin ready', () async {
    expect(scheduler.enabled, isTrue);

    status.value = const PushStatus(permission: PushPermission.denied);
    expect(scheduler.enabled, isFalse);

    final failing = CareReminderScheduler(
      notifications: _FakeNotifications()..initOk = false,
      log: log,
      pushStatus: ValueNotifier(
        const PushStatus(permission: PushPermission.granted),
      ),
      clock: () => now,
      location: () => _edmonton,
    );
    await failing.start(onTap: (_) {});
    expect(failing.enabled, isFalse);
    failing.dispose();
  });

  test('permission revoked cancels what it scheduled', () async {
    await scheduler.sync([
      _plant(
        _fern,
        'Boston fern',
        tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 21))],
      ),
    ]);
    expect(notifications.scheduled, hasLength(1));
    status.value = const PushStatus(permission: PushPermission.denied);
    await scheduler.idle;
    expect(notifications.scheduled, isEmpty);
  });

  test('permission unknown: a sync leaves pending reminders alone', () async {
    final fern = _plant(
      _fern,
      'Boston fern',
      tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 21))],
    );
    await scheduler.sync([fern]);
    expect(notifications.scheduled, hasLength(1));

    // A cold start whose permission read has not happened (or failed): the
    // server may still skip this phone, so nothing is cancelled.
    status.value = const PushStatus();
    await scheduler.idle;
    await scheduler.sync([]);
    expect(notifications.scheduled, hasLength(1));
    expect(notifications.cancelled, isEmpty);
  });

  test('permission unknown from the start: nothing cancelled', () async {
    notifications.scheduled[careReminderId(
      _ivy,
      CareType.watering,
    )] = _Scheduled(
      careReminderId(_ivy, CareType.watering),
      'Time to water Ivy',
      'Tap to log it.',
      '/my-plants/$_ivy',
      tz.TZDateTime(_edmonton, 2026, 12, 22, 9),
    );
    scheduler.dispose();
    status.value = const PushStatus();
    scheduler = CareReminderScheduler(
      notifications: notifications,
      log: log,
      pushStatus: status,
      clock: () => now,
      location: () => _edmonton,
    );
    await scheduler.start(onTap: (_) {});
    await scheduler.sync([]);
    expect(notifications.cancelled, isEmpty);
    expect(notifications.scheduled, hasLength(1));
  });

  test('denied: owned reminders cancelled and the flag false', () async {
    await scheduler.sync([
      _plant(
        _fern,
        'Boston fern',
        tasks: [NextTask(type: CareType.watering, due: _at(2026, 12, 21))],
      ),
    ]);
    status.value = const PushStatus(permission: PushPermission.denied);
    await scheduler.idle;
    expect(notifications.scheduled, isEmpty);
    expect(scheduler.enabled, isFalse);
  });

  group('resync re-registration (PR review #3 follow-up)', () {
    late int resyncs;
    late CareReminderScheduler counted;

    setUp(() async {
      resyncs = 0;
      counted = CareReminderScheduler(
        notifications: notifications,
        log: log,
        pushStatus: status,
        onResynced: () => resyncs++,
        clock: () => now,
        location: () => _edmonton,
      );
      await counted.start(onTap: (_) {});
    });

    tearDown(() => counted.dispose());

    List<MyPlant> ivy(DateTime due) => [
      _plant(
        _ivy,
        'Ivy',
        tasks: [NextTask(type: CareType.watering, due: due)],
      ),
    ];

    test('a sync that changes the schedule asks once; an unchanged one '
        'does not', () async {
      await counted.sync(ivy(_at(2026, 12, 21, 15)));
      expect(resyncs, 1);

      await counted.sync(ivy(_at(2026, 12, 21, 15)));
      expect(resyncs, 1, reason: 'nothing changed');

      // The next occurrence (care logged): rescheduled, asks again.
      await counted.sync(ivy(_at(2026, 12, 28, 15)));
      expect(resyncs, 2);

      // The plant removed: its reminder cancelled, asks again.
      await counted.sync(const []);
      expect(resyncs, 3);
    });

    test('a sync that turns local reminders off does not ask (the flag '
        'reaches the server itself)', () async {
      await counted.sync(ivy(_at(2026, 12, 21, 15)));
      expect(resyncs, 1);

      status.value = const PushStatus(permission: PushPermission.denied);
      await counted.idle;

      expect(counted.enabled, isFalse);
      expect(resyncs, 1);
    });
  });

  group('iOS pending-notification cap (PR review #4)', () {
    String uuid(int i) =>
        '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';
    List<MyPlant> plants(int count) => [
      for (var i = 0; i < count; i++)
        _plant(
          uuid(i),
          'Plant $i',
          tasks: [
            NextTask(type: CareType.watering, due: _at(2026, 12, 21, 15)),
          ],
        ),
    ];

    test('at the cap: every reminder scheduled, local reminders on', () async {
      await scheduler.sync(plants(careReminderPendingCap));

      expect(notifications.scheduled, hasLength(careReminderPendingCap));
      expect(scheduler.enabled, isTrue);
    });

    test('over the cap: none scheduled, local reminders reported off so the '
        'server keeps pushing', () async {
      await scheduler.sync(plants(2));
      expect(notifications.scheduled, hasLength(2));

      await scheduler.sync(plants(careReminderPendingCap + 1));

      expect(notifications.scheduled, isEmpty);
      expect(scheduler.enabled, isFalse);

      // A permission refresh does not flip it back while still over.
      status.value = const PushStatus(permission: PushPermission.denied);
      status.value = const PushStatus(permission: PushPermission.granted);
      await scheduler.idle;
      expect(scheduler.enabled, isFalse);
      expect(notifications.scheduled, isEmpty);

      // Back under the cap: on again, scheduled.
      await scheduler.sync(plants(3));
      expect(scheduler.enabled, isTrue);
      expect(notifications.scheduled, hasLength(3));
    });
  });

  test('ids are stable, distinct per type and 31-bit', () {
    final water = careReminderId(_fern, CareType.watering);
    final feed = careReminderId(_fern, CareType.fertilizing);
    expect(water, isNot(feed));
    expect(water, careReminderId(_fern, CareType.watering));
    expect(water, inInclusiveRange(0, 0x7fffffff));
    // FNV-1a, so the value is fixed across runs (never String.hashCode).
    expect(careReminderId('a', CareType.watering), 0x640c292c);
    expect(careReminderId('a', CareType.fertilizing), 0x640c292d);
  });

  group('taps', () {
    test('tap_payload_routes_to_plant', () async {
      final routes = <String>[];
      final taps = CareReminderTaps(go: routes.add);
      await taps.handle('/my-plants/$_fern');
      expect(routes, ['/my-plants/$_fern']);
    });

    test('an upper-case uuid payload opens the lower-cased plant', () async {
      final routes = <String>[];
      await CareReminderTaps(
        go: routes.add,
      ).handle('/my-plants/${_fern.toUpperCase()}');
      expect(routes, ['/my-plants/$_fern']);
    });

    test('a foreign or malformed payload opens the list', () async {
      final routes = <String>[];
      final taps = CareReminderTaps(go: routes.add);
      await taps.handle('/forum/topics/1');
      await taps.handle(null);
      await taps.handle('/my-plants/not-a-uuid');
      expect(routes, ['/my-plants', '/my-plants', '/my-plants']);
    });

    test('a cold-start tap waits for the session restore', () async {
      final routes = <String>[];
      var restored = false;
      final taps = CareReminderTaps(
        go: (r) {
          expect(restored, isTrue);
          routes.add(r);
        },
        awaitAuthRestore: () async {
          await Future<void>.delayed(Duration.zero);
          restored = true;
        },
      );
      await taps.handle('/my-plants/$_fern', coldStart: true);
      expect(routes, ['/my-plants/$_fern']);
    });

    test('the launch tap routes once start() completes', () async {
      final fresh = _FakeNotifications()..launch = '/my-plants/$_ivy';
      final routes = <String>[];
      final s = CareReminderScheduler(
        notifications: fresh,
        log: log,
        pushStatus: status,
        clock: () => now,
        location: () => _edmonton,
      );
      final launch = await s.start(onTap: (_) {});
      expect(launch, '/my-plants/$_ivy');
      await CareReminderTaps(go: routes.add).handle(launch, coldStart: true);
      expect(routes, ['/my-plants/$_ivy']);
      s.dispose();
    });
  });
}

class _Scheduled {
  _Scheduled(this.id, this.title, this.body, this.payload, this.at);
  final int id;
  final String title;
  final String body;
  final String payload;
  final tz.TZDateTime at;
}

class _FakeNotifications implements CareNotifications {
  final Map<int, _Scheduled> scheduled = {};
  final List<int> cancelled = [];
  int scheduleCalls = 0;
  bool initOk = true;
  String? launch;

  void fire(int id) => scheduled.remove(id);

  @override
  Future<bool> initialize({
    required void Function(String? payload) onTap,
  }) async => initOk;

  @override
  Future<String?> launchPayload() async => launch;

  @override
  Future<List<PendingNotificationRequest>> pending() async => [
    for (final s in scheduled.values)
      PendingNotificationRequest(s.id, s.title, s.body, s.payload),
  ];

  @override
  Future<void> cancel(int id) async {
    cancelled.add(id);
    scheduled.remove(id);
  }

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required String payload,
    required tz.TZDateTime at,
  }) async {
    scheduleCalls++;
    scheduled[id] = _Scheduled(id, title, body, payload, at);
  }
}

class _MemoryLog implements CareReminderLog {
  Set<String> keys = {};

  @override
  Future<Set<String>> load() async => {...keys};

  @override
  Future<void> save(Set<String> next) async => keys = {...next};
}
