// Local care reminders (My Plants slice 3, task 8): what the scheduler puts
// on the phone, and the claims it reports to the server. Dates are built
// with local `DateTime(...)` constructors so "9:00 local" holds in any zone.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/reminders/care_reminder_scheduler.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/push_registration_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _monstera = '3f0c1d2e-4b5a-4c6d-8e7f-9a0b1c2d3e4f';
const _pothos = '7a8b9c0d-1e2f-4a3b-8c4d-5e6f7a8b9c0d';

/// Saturday 2026-12-19, 08:00 local.
final _now = DateTime(2026, 12, 19, 8);

/// The task uuid the mirror gives [plant]'s [type] task in these tests.
String _taskUuid(String plant, String type) =>
    '${type == 'watering' ? 'a' : 'b'}${plant.substring(1)}';

MyPlant _plant(
  String uuid,
  String name, {
  DateTime? water,
  DateTime? feed,
  bool reminders = true,
  bool withTaskUuids = true,
}) => MyPlant(
  uuid: uuid,
  commonName: name,
  scientificName: '',
  health: const MyPlantHealth(status: 'healthy', label: 'Healthy', source: ''),
  nextTasks: [
    if (water != null)
      NextTask(
        uuid: withTaskUuids ? _taskUuid(uuid, 'watering') : null,
        taskType: 'watering',
        scheduledDate: water,
      ),
    if (feed != null)
      NextTask(
        uuid: withTaskUuids ? _taskUuid(uuid, 'fertilizing') : null,
        taskType: 'fertilizing',
        scheduledDate: feed,
      ),
  ],
  care: CareSettings(remindersEnabled: reminders),
);

LocalCareClaim _claim(String plant, String type, DateTime due) =>
    LocalCareClaim(taskUuid: _taskUuid(plant, type), scheduledDate: due);

class _Scheduled {
  _Scheduled(this.id, this.at, this.title, this.body, this.payload);

  final int id;
  final DateTime at;
  final String title;
  final String body;
  final String payload;
}

/// Hand fake of the plugin: what is pending, what was cancelled.
class _FakeNotifier implements LocalNotifier {
  bool granted = true;
  Object? scheduleError;
  bool grantOnAsk = true;
  int asks = 0;
  final Map<int, _Scheduled> pending = {};
  final List<int> cancelled = [];

  @override
  Future<bool> hasPermission() async => granted;

  @override
  Future<bool> ensurePermission() async {
    asks++;
    granted = grantOnAsk;
    return granted;
  }

  @override
  Future<void> schedule(
    int id,
    DateTime at,
    String title,
    String body,
    String payload,
  ) async {
    final error = scheduleError;
    if (error != null) throw error;
    pending[id] = _Scheduled(id, at, title, body, payload);
  }

  @override
  Future<void> cancelIds(Iterable<int> ids) async {
    for (final id in ids) {
      cancelled.add(id);
      pending.remove(id);
    }
  }
}

void main() {
  late _FakeNotifier notifier;
  late SharedPreferences prefs;
  late CareReminderScheduler scheduler;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    notifier = _FakeNotifier();
    scheduler = CareReminderScheduler(notifier, prefs);
  });

  test('stableId is FNV-1a over UTF-8, masked to 31 bits', () {
    expect(stableId(_monstera, 'watering'), 27041215);
    expect(stableId(_monstera, 'fertilizing'), 2099285841);
    expect(
      stableId(_monstera, 'watering'),
      isNot(stableId(_pothos, 'watering')),
    );
  });

  test('schedules one per due type for plants with reminders on', () async {
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        water: DateTime(2026, 12, 21, 17),
        feed: DateTime(2027, 1, 5, 17),
      ),
    ], _now);

    expect(notifier.pending, hasLength(2));
    final water = notifier.pending[stableId(_monstera, 'watering')]!;
    expect(water.at, DateTime(2026, 12, 21, careReminderHour));
    expect(water.title, 'Water Monstera');
    expect(water.body, 'Due today');
    expect(water.payload, 'my-plants/$_monstera');
    final feed = notifier.pending[stableId(_monstera, 'fertilizing')]!;
    expect(feed.at, DateTime(2027, 1, 5, careReminderHour));
    expect(feed.title, 'Fertilize Monstera');
  });

  test('skips reminders-off plants and past tasks', () async {
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        // Due today, before its 9:00 fire time: scheduled.
        water: DateTime(2026, 12, 19, 17),
        // Late: skipped.
        feed: DateTime(2026, 12, 17, 17),
      ),
      _plant(
        _pothos,
        'Pothos',
        water: DateTime(2026, 12, 22, 17),
        reminders: false,
      ),
    ], _now);

    expect(notifier.pending.keys, [stableId(_monstera, 'watering')]);

    // Past 9:00 on the due day: today's reminder is not scheduled again,
    // and the one that fired at 9:00 is left alone (not cancelled).
    notifier.pending.clear(); // delivered
    await scheduler.sync([
      _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 19, 17)),
    ], DateTime(2026, 12, 19, 10));
    expect(notifier.pending, isEmpty);
    expect(notifier.cancelled, isEmpty);
  });

  test('claims are exactly the scheduled reminders', () async {
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        water: DateTime(2026, 12, 21, 17),
        // Late: not scheduled, so not claimed.
        feed: DateTime(2026, 12, 17, 17),
      ),
      _plant(_pothos, 'Pothos', water: DateTime(2026, 12, 22, 17)),
    ], _now);

    expect(notifier.pending, hasLength(2));
    expect(scheduler.claims.toSet(), {
      _claim(_monstera, 'watering', DateTime(2026, 12, 21, 17)),
      _claim(_pothos, 'watering', DateTime(2026, 12, 22, 17)),
    });
  });

  test('a reminder that already fired today stays claimed', () async {
    final dueToday = DateTime(2026, 12, 19, 17);
    await scheduler.sync([
      _plant(_monstera, 'Monstera', water: dueToday),
    ], _now);
    expect(scheduler.claims, [_claim(_monstera, 'watering', dueToday)]);
    notifier.cancelled.clear();

    // 10:00, a new app run: the 9:00 reminder fired, and the server must
    // still skip its push at 17:00.
    final next = CareReminderScheduler(notifier, prefs);
    await next.sync([
      _plant(_monstera, 'Monstera', water: dueToday),
    ], DateTime(2026, 12, 19, 10));

    expect(next.claims, [_claim(_monstera, 'watering', dueToday)]);
    // A delivered reminder is never cancelled out of the tray.
    expect(notifier.cancelled, isEmpty);

    // The next day it no longer counts.
    await next.sync([
      _plant(_monstera, 'Monstera', water: dueToday),
    ], DateTime(2026, 12, 20, 8));
    expect(next.claims, isEmpty);
  });

  test('stored claims follow the same rule as a sync (cold start)', () async {
    expect(CareReminderScheduler.storedClaimsIn(prefs, _now), isNull);

    final today = DateTime(2026, 12, 19, 17);
    final later = DateTime(2026, 12, 21, 17);
    await scheduler.sync([
      _plant(_monstera, 'Monstera', water: today),
      _plant(_pothos, 'Pothos', water: later),
    ], _now);
    final synced = scheduler.claims;
    expect(synced, hasLength(2));

    // The process restarts at 10:00: the 9:00 reminder fired today and
    // still counts, the one for the 21st is still to come.
    final at10 = DateTime(2026, 12, 19, 10);
    expect(
      CareReminderScheduler.storedClaimsIn(prefs, at10)!.toSet(),
      synced.toSet(),
    );
    // The next day the fired one no longer counts.
    expect(
      CareReminderScheduler.storedClaimsIn(prefs, DateTime(2026, 12, 20, 10)),
      [_claim(_pothos, 'watering', later)],
    );
  });

  test(
    'a task first seen after its 9:00 is neither scheduled nor claimed',
    () async {
      await scheduler.sync([
        _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 19, 17)),
      ], DateTime(2026, 12, 19, 10));

      expect(notifier.pending, isEmpty);
      expect(scheduler.claims, isEmpty);
    },
  );

  test('a task without a uuid is scheduled but not claimed', () async {
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        water: DateTime(2026, 12, 21, 17),
        withTaskUuids: false,
      ),
    ], _now);

    expect(notifier.pending, hasLength(1));
    expect(scheduler.claims, isEmpty);
  });

  test(
    'a reminder list from an older build is cancelled and rebuilt',
    () async {
      SharedPreferences.setMockInitialValues({
        'my_plants.care_reminder_ids': ['111', '222'],
      });
      prefs = await SharedPreferences.getInstance();
      final next = CareReminderScheduler(notifier, prefs);

      await next.sync([
        _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
      ], _now);

      expect(notifier.cancelled, containsAll([111, 222]));
      expect(prefs.getStringList('my_plants.care_reminder_ids'), isNull);
      expect(notifier.pending.keys, [stableId(_monstera, 'watering')]);
      expect(next.claims, hasLength(1));
    },
  );

  test('skips tasks beyond the 30-day window', () async {
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        water: DateTime(2027, 1, 10, 17),
        feed: DateTime(2027, 2, 1, 17),
      ),
    ], _now);

    expect(notifier.pending.keys, [stableId(_monstera, 'watering')]);
  });

  List<MyPlant> manyPlants(int n) => [
    for (var i = 0; i < n; i++)
      _plant(
        '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
        'Plant $i',
        // Two plants a day, oldest last so the sort matters.
        water: DateTime(2026, 12, 20 + (n - 1 - i) ~/ 2, 17),
      ),
  ];

  test('caps at 48 soonest', () async {
    await scheduler.sync(manyPlants(60), _now);

    expect(notifier.pending, hasLength(careReminderCap));
    final latest = notifier.pending.values
        .map((s) => s.at)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    // 48 reminders at two a day fill Dec 20 .. Jan 12.
    expect(latest, DateTime(2027, 1, 12, careReminderHour));
  });

  test('claims leave out the tasks the cap dropped', () async {
    final plants = [
      for (var i = 0; i < 48; i++)
        _plant(
          '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
          'Plant $i',
          water: DateTime(2026, 12, 20, 6).add(Duration(hours: 12 * i)),
        ),
      _plant(_pothos, 'Pothos', water: DateTime(2027, 1, 15, 17)),
    ];
    await scheduler.sync(plants, _now);

    expect(notifier.pending, hasLength(careReminderCap));
    expect(scheduler.claims, hasLength(careReminderCap));
    expect(
      scheduler.claims.map((c) => c.taskUuid),
      isNot(contains(_taskUuid(_pothos, 'watering'))),
    );
  });

  test('resync cancels previous ids', () async {
    await scheduler.sync([
      _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
      _plant(_pothos, 'Pothos', water: DateTime(2026, 12, 22, 17)),
    ], _now);
    expect(notifier.pending, hasLength(2));

    // Pothos removed; a new scheduler (a new app run) reads the ids back.
    final next = CareReminderScheduler(notifier, prefs);
    await next.sync([
      _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 23, 17)),
    ], _now);

    expect(
      notifier.cancelled,
      containsAll([
        stableId(_monstera, 'watering'),
        stableId(_pothos, 'watering'),
      ]),
    );
    expect(notifier.pending.keys, [stableId(_monstera, 'watering')]);
    expect(
      notifier.pending.values.single.at,
      DateTime(2026, 12, 23, careReminderHour),
    );
  });

  test('signs out cancels all', () async {
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        water: DateTime(2026, 12, 21, 17),
        feed: DateTime(2026, 12, 30, 17),
      ),
    ], _now);
    expect(scheduler.claims, hasLength(2));

    await scheduler.cancelAll();

    expect(notifier.pending, isEmpty);
    expect(scheduler.claims, isEmpty);
    // Nothing left for the next account's first sync to cancel.
    notifier.cancelled.clear();
    await CareReminderScheduler(notifier, prefs).cancelAll();
    expect(notifier.cancelled, isEmpty);
  });

  test('claims only when permission granted', () async {
    final plants = [
      _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
    ];

    notifier
      ..granted = false
      ..grantOnAsk = false;
    await scheduler.sync(plants, _now);
    expect(notifier.asks, 1);
    expect(notifier.pending, isEmpty);
    expect(scheduler.claims, isEmpty);

    // Asked once per install: a second sync does not ask again.
    await scheduler.sync(plants, _now);
    expect(notifier.asks, 1);
    expect(scheduler.claims, isEmpty);

    // Turned on in the OS settings: the next sync schedules.
    notifier.granted = true;
    await scheduler.sync(plants, _now);
    expect(notifier.pending, hasLength(1));
    expect(scheduler.claims, hasLength(1));

    // Revoked again: nothing scheduled, nothing claimed.
    notifier.granted = false;
    await scheduler.sync(plants, _now);
    expect(notifier.pending, isEmpty);
    expect(scheduler.claims, isEmpty);
  });

  test('does not ask for permission before a plant has reminders on', () async {
    notifier.granted = false;
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        water: DateTime(2026, 12, 21, 17),
        reminders: false,
      ),
    ], _now);
    expect(notifier.asks, 0);

    await scheduler.sync([
      _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
    ], _now);
    expect(notifier.asks, 1);
    expect(notifier.pending, hasLength(1));
  });

  _providerTests();
}

/// What the sync provider sees: the signed-in uid and My Plants.
class _Session extends Notifier<(String?, MyPlantsView)> {
  @override
  (String?, MyPlantsView) build() => (null, const MyPlantsView());

  void set(String? uid, MyPlantsView view) => state = (uid, view);
}

final _session = NotifierProvider<_Session, (String?, MyPlantsView)>(
  _Session.new,
);

/// Records the claims handed to push registration.
class _Registration extends PushRegistrationService {
  _Registration()
    : super(
        ApiService(baseUrl: 'http://fake.local'),
        installationId: () async => 'install-1',
        platform: 'ios',
      );

  final List<List<LocalCareClaim>> reports = [];

  @override
  void setLocalCareClaims(List<LocalCareClaim> claims) => reports.add(claims);

  Future<List<LocalCareClaim>?> Function()? loader;

  @override
  void setColdStartClaimsLoader(
    Future<List<LocalCareClaim>?> Function() load,
  ) => loader = load;
}

/// Lets the sync's fake-zone microtasks and real prefs futures settle.
Future<void> _drain(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
}

void _providerTests() {
  testWidgets('the sync provider schedules after the debounce, reports the '
      'claims, and cancels everything on sign-out', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final notifier = _FakeNotifier();
    final registration = _Registration();
    final container = ProviderContainer(
      overrides: [
        localNotifierProvider.overrideWithValue(notifier),
        // iOS: flutter test runs as Android, where local reminders are off.
        localCareRemindersOnProvider.overrideWithValue(true),
        pushRegistrationServiceProvider.overrideWithValue(registration),
        currentUserIdProvider.overrideWith((ref) => ref.watch(_session).$1),
        myPlantsViewProvider.overrideWith((ref) => ref.watch(_session).$2),
        myPlantsClockProvider.overrideWithValue(() => _now),
      ],
    );
    addTearDown(container.dispose);
    container.listen(careReminderSyncProvider, (_, _) {});

    container
        .read(_session.notifier)
        .set(
          'user-1',
          MyPlantsView(
            loaded: true,
            plants: [
              _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
            ],
          ),
        );
    await tester.pump(const Duration(seconds: 1));
    expect(notifier.pending, isEmpty, reason: 'still debouncing');
    await tester.pump(const Duration(seconds: 1));
    await _drain(tester);
    expect(notifier.pending, hasLength(1));
    expect(registration.reports.last, [
      _claim(_monstera, 'watering', DateTime(2026, 12, 21, 17)),
    ]);

    container.read(_session.notifier).set(null, const MyPlantsView());
    await _drain(tester);
    expect(notifier.pending, isEmpty);
    expect(registration.reports.last, isEmpty);
  });

  testWidgets('a failed sync reports no claims', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final notifier = _FakeNotifier();
    final registration = _Registration();
    final container = ProviderContainer(
      overrides: [
        localNotifierProvider.overrideWithValue(notifier),
        // iOS: flutter test runs as Android, where local reminders are off.
        localCareRemindersOnProvider.overrideWithValue(true),
        pushRegistrationServiceProvider.overrideWithValue(registration),
        currentUserIdProvider.overrideWith((ref) => ref.watch(_session).$1),
        myPlantsViewProvider.overrideWith((ref) => ref.watch(_session).$2),
        myPlantsClockProvider.overrideWithValue(() => _now),
      ],
    );
    addTearDown(container.dispose);
    container.listen(careReminderSyncProvider, (_, _) {});
    MyPlantsView view(DateTime water) => MyPlantsView(
      loaded: true,
      plants: [_plant(_monstera, 'Monstera', water: water)],
    );

    container
        .read(_session.notifier)
        .set('user-1', view(DateTime(2026, 12, 21, 17)));
    await tester.pump(const Duration(seconds: 2));
    await _drain(tester);
    expect(registration.reports.last, hasLength(1));

    notifier.scheduleError = StateError('plugin down');
    container
        .read(_session.notifier)
        .set('user-1', view(DateTime(2026, 12, 22, 17)));
    await tester.pump(const Duration(seconds: 2));
    await _drain(tester);

    expect(registration.reports.last, isEmpty);
  });
  ProviderContainer containerFor(
    _FakeNotifier notifier,
    _Registration registration,
  ) => ProviderContainer(
    overrides: [
      localNotifierProvider.overrideWithValue(notifier),
      // iOS: flutter test runs as Android, where local reminders are off.
      localCareRemindersOnProvider.overrideWithValue(true),
      pushRegistrationServiceProvider.overrideWithValue(registration),
      currentUserIdProvider.overrideWith((ref) => ref.watch(_session).$1),
      myPlantsViewProvider.overrideWith((ref) => ref.watch(_session).$2),
      myPlantsClockProvider.overrideWithValue(() => _now),
    ],
  );

  testWidgets('a switch to another account cancels every reminder and '
      'reports no claims before its plants load', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final notifier = _FakeNotifier();
    final registration = _Registration();
    final container = containerFor(notifier, registration);
    addTearDown(container.dispose);
    container.listen(careReminderSyncProvider, (_, _) {});

    container
        .read(_session.notifier)
        .set(
          'user-1',
          MyPlantsView(
            loaded: true,
            plants: [
              _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
            ],
          ),
        );
    await tester.pump(const Duration(seconds: 2));
    await _drain(tester);
    expect(notifier.pending, hasLength(1));

    // Straight to another account; its mirror has not loaded yet.
    container.read(_session.notifier).set('user-2', const MyPlantsView());
    await _drain(tester);

    expect(notifier.pending, isEmpty);
    expect(registration.reports.last, isEmpty);
  });

  testWidgets('without local reminders (Android) nothing is scheduled and '
      'earlier reminders are cancelled', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    final notifier = _FakeNotifier();
    // A reminder an earlier build scheduled.
    await tester.runAsync(
      () => CareReminderScheduler(notifier, prefs!).sync([
        _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
      ], _now),
    );
    expect(notifier.pending, hasLength(1));

    final registration = _Registration();
    final container = ProviderContainer(
      overrides: [
        localNotifierProvider.overrideWithValue(notifier),
        pushRegistrationServiceProvider.overrideWithValue(registration),
        currentUserIdProvider.overrideWith((ref) => ref.watch(_session).$1),
        myPlantsViewProvider.overrideWith((ref) => ref.watch(_session).$2),
        myPlantsClockProvider.overrideWithValue(() => _now),
        localCareRemindersOnProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    container.listen(careReminderSyncProvider, (_, _) {});

    container
        .read(_session.notifier)
        .set(
          'user-1',
          MyPlantsView(
            loaded: true,
            plants: [
              _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 22, 17)),
            ],
          ),
        );
    await tester.pump(const Duration(seconds: 2));
    await _drain(tester);

    expect(notifier.pending, isEmpty);
    expect(registration.reports.last, isEmpty);
  });

  testWidgets('without local reminders (Android) a signed-in start cancels '
      'leftovers before the plants load', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    final notifier = _FakeNotifier();
    await tester.runAsync(
      () => CareReminderScheduler(notifier, prefs!).sync([
        _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
      ], _now),
    );
    expect(notifier.pending, hasLength(1));

    final container = ProviderContainer(
      overrides: [
        localNotifierProvider.overrideWithValue(notifier),
        pushRegistrationServiceProvider.overrideWithValue(_Registration()),
        currentUserIdProvider.overrideWith((ref) => ref.watch(_session).$1),
        myPlantsViewProvider.overrideWith((ref) => ref.watch(_session).$2),
        myPlantsClockProvider.overrideWithValue(() => _now),
        localCareRemindersOnProvider.overrideWithValue(false),
      ],
    );
    addTearDown(container.dispose);
    // Signed in, but the mirror never loads (offline, or an error).
    container.read(_session.notifier).set('user-1', const MyPlantsView());
    container.listen(careReminderSyncProvider, (_, _) {});
    await _drain(tester);

    expect(notifier.pending, isEmpty);
  });

  testWidgets('a cold start with no account cancels reminders left behind', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    final notifier = _FakeNotifier();
    await tester.runAsync(
      () => CareReminderScheduler(notifier, prefs!).sync([
        _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
      ], _now),
    );
    expect(notifier.pending, hasLength(1));

    final container = containerFor(notifier, _Registration());
    addTearDown(container.dispose);
    container.listen(careReminderSyncProvider, (_, _) {});
    await _drain(tester);

    expect(notifier.pending, isEmpty);
  });

  testWidgets('a cold start with no account and nothing left touches no '
      'reminder', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final notifier = _FakeNotifier();
    final container = containerFor(notifier, _Registration());
    addTearDown(container.dispose);
    container.listen(careReminderSyncProvider, (_, _) {});
    await _drain(tester);

    expect(notifier.cancelled, isEmpty);
    expect(notifier.asks, 0);
  });
  testWidgets('the sync gives push registration the stored claims for a '
      'cold start', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await tester.runAsync(SharedPreferences.getInstance);
    final notifier = _FakeNotifier();
    final water = DateTime(2026, 12, 21, 17);
    await tester.runAsync(
      () => CareReminderScheduler(
        notifier,
        prefs!,
      ).sync([_plant(_monstera, 'Monstera', water: water)], _now),
    );

    final registration = _Registration();
    final container = containerFor(notifier, registration);
    addTearDown(container.dispose);
    container.read(_session.notifier).set('user-1', const MyPlantsView());
    container.listen(careReminderSyncProvider, (_, _) {});

    final loader = registration.loader;
    expect(loader, isNotNull);
    final claims = await tester.runAsync(loader!);
    expect(claims, [_claim(_monstera, 'watering', water)]);
    await _drain(tester);
  });

  group('boundedCareReminderInit', () {
    test('passes the launch payload through', () async {
      expect(await boundedCareReminderInit(() async => 'care'), 'care');
    });

    test('a plugin that throws starts the app without a payload', () async {
      expect(
        await boundedCareReminderInit(() async => throw StateError('x')),
        isNull,
      );
    });

    test('a plugin that hangs gives up after the bound', () async {
      final watch = Stopwatch()..start();
      final result = await boundedCareReminderInit(
        () => Completer<String?>().future,
        timeout: const Duration(milliseconds: 50),
      );
      expect(result, isNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('the app waits at most three seconds', () {
      expect(careReminderInitTimeout, const Duration(seconds: 3));
    });
  });
}
