// Local care reminders (My Plants slice 3, task 8): what the scheduler puts
// on the phone, and the horizon it reports to the server. Dates are built
// with local `DateTime(...)` constructors so "9:00 local" holds in any zone.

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

MyPlant _plant(
  String uuid,
  String name, {
  DateTime? water,
  DateTime? feed,
  bool reminders = true,
}) => MyPlant(
  uuid: uuid,
  commonName: name,
  scientificName: '',
  health: const MyPlantHealth(status: 'healthy', label: 'Healthy', source: ''),
  nextTasks: [
    if (water != null) NextTask(taskType: 'watering', scheduledDate: water),
    if (feed != null) NextTask(taskType: 'fertilizing', scheduledDate: feed),
  ],
  care: CareSettings(remindersEnabled: reminders),
);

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

    // Past 9:00 on the due day: today's reminder is no longer scheduled.
    await scheduler.sync([
      _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 19, 17)),
    ], DateTime(2026, 12, 19, 10));
    expect(notifier.pending, isEmpty);
  });

  test('a task due today after its 9:00 keeps the horizon below it', () async {
    final tenAm = DateTime(2026, 12, 19, 10);
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        // 9:00 gone: not reminded, so the server must still push it.
        water: DateTime(2026, 12, 19, 17),
        feed: DateTime(2026, 12, 25, 17),
      ),
    ], tenAm);

    expect(notifier.pending.keys, [stableId(_monstera, 'fertilizing')]);
    expect(
      scheduler.horizon,
      DateTime(2026, 12, 19, 17).subtract(const Duration(seconds: 1)),
    );

    // Due earlier today than now: nothing ahead is covered, so no horizon.
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        water: DateTime(2026, 12, 19, 7),
        feed: DateTime(2026, 12, 25, 17),
      ),
    ], tenAm);
    expect(notifier.pending, hasLength(1));
    expect(scheduler.horizon, isNull);

    // A late task (an earlier day) does not lower the horizon.
    await scheduler.sync([
      _plant(
        _monstera,
        'Monstera',
        water: DateTime(2026, 12, 17, 17),
        feed: DateTime(2026, 12, 25, 17),
      ),
    ], tenAm);
    expect(scheduler.horizon, tenAm.add(careReminderWindow));
  });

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

  test('horizon is the last scheduled time when capped', () async {
    // 48 tasks twelve hours apart, then one more that the cap drops.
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
    expect(
      notifier.pending.containsKey(stableId(_pothos, 'watering')),
      isFalse,
    );
    // The last kept task's due time: the server skips only tasks due by
    // the horizon, and every one of those is on the phone.
    expect(
      scheduler.horizon,
      DateTime(2026, 12, 20, 6).add(const Duration(hours: 12 * 47)),
    );
  });

  test('a cap that splits a due time keeps the horizon below the dropped '
      'task', () async {
    // 49 tasks due at the same moment: one is dropped, and the horizon
    // must not cover it.
    final dropped = DateTime(2026, 12, 25, 17);
    await scheduler.sync([
      for (var i = 0; i < 49; i++)
        _plant(
          '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
          'Plant $i',
          water: dropped,
        ),
    ], _now);

    expect(notifier.pending, hasLength(careReminderCap));
    expect(scheduler.horizon, isNotNull);
    expect(scheduler.horizon!.isBefore(dropped), isTrue);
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
    expect(scheduler.horizon, isNotNull);

    await scheduler.cancelAll();

    expect(notifier.pending, isEmpty);
    expect(scheduler.horizon, isNull);
    // Nothing left for the next account's first sync to cancel.
    notifier.cancelled.clear();
    await CareReminderScheduler(notifier, prefs).cancelAll();
    expect(notifier.cancelled, isEmpty);
  });

  test('reports horizon only when permission granted', () async {
    final plants = [
      _plant(_monstera, 'Monstera', water: DateTime(2026, 12, 21, 17)),
    ];

    notifier
      ..granted = false
      ..grantOnAsk = false;
    await scheduler.sync(plants, _now);
    expect(notifier.asks, 1);
    expect(notifier.pending, isEmpty);
    expect(scheduler.horizon, isNull);

    // Asked once per install: a second sync does not ask again.
    await scheduler.sync(plants, _now);
    expect(notifier.asks, 1);
    expect(scheduler.horizon, isNull);

    // Turned on in the OS settings: the next sync schedules.
    notifier.granted = true;
    await scheduler.sync(plants, _now);
    expect(notifier.pending, hasLength(1));
    // Uncapped: the end of the 30-day window.
    expect(scheduler.horizon, _now.add(careReminderWindow));

    // Revoked again: nothing scheduled, no horizon.
    notifier.granted = false;
    await scheduler.sync(plants, _now);
    expect(notifier.pending, isEmpty);
    expect(scheduler.horizon, isNull);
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

/// Records the horizons handed to push registration.
class _Registration extends PushRegistrationService {
  _Registration()
    : super(
        ApiService(baseUrl: 'http://fake.local'),
        installationId: () async => 'install-1',
        platform: 'ios',
      );

  final List<DateTime?> horizons = [];

  @override
  void setLocalCareHorizon(DateTime? until) => horizons.add(until);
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
      'horizon, and cancels everything on sign-out', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final notifier = _FakeNotifier();
    final registration = _Registration();
    final container = ProviderContainer(
      overrides: [
        localNotifierProvider.overrideWithValue(notifier),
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
    expect(registration.horizons.last, _now.add(careReminderWindow));

    container.read(_session.notifier).set(null, const MyPlantsView());
    await _drain(tester);
    expect(notifier.pending, isEmpty);
    expect(registration.horizons.last, isNull);
  });

  testWidgets('a failed sync reports a null horizon', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final notifier = _FakeNotifier();
    final registration = _Registration();
    final container = ProviderContainer(
      overrides: [
        localNotifierProvider.overrideWithValue(notifier),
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
    expect(registration.horizons.last, isNotNull);

    notifier.scheduleError = StateError('plugin down');
    container
        .read(_session.notifier)
        .set('user-1', view(DateTime(2026, 12, 22, 17)));
    await tester.pump(const Duration(seconds: 2));
    await _drain(tester);

    expect(registration.horizons.last, isNull);
  });
}
