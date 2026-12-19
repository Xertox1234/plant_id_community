import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart'
    show SeenRejectionsStore;
import 'package:plant_community_mobile/features/my_plants/data/my_plants_repository.dart'
    show MirrorSnapshot;
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/my_plants_screen.dart';
import 'package:plant_community_mobile/features/my_plants/providers.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/plant_grid_card.dart';
import 'package:plant_community_mobile/features/scan/capture_steps.dart';
import 'package:plant_community_mobile/features/scan/scan_decisions.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/features/scan/scan_job_tracker.dart';
import 'package:plant_community_mobile/features/scan/widgets/short_scan_card.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';

import '../scan/fake_scan_job_tracker.dart';

const _uid = 'u1';
const _monstera = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a51';
const _lily = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a52';
const _pothos = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a53';
const _snake = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a54';

/// Noon local time on the day every test runs on.
final _now = DateTime(2026, 12, 18, 12);

String _at(int dayOffset) =>
    DateTime(2026, 12, 18 + dayOffset, 9).toUtc().toIso8601String();

/// Four plants shaped like the mockup's: long scientific names, none with a
/// photo (photos would reach the network cache in a widget test).
Map<String, Map<String, dynamic>> _mirror() => {
  _monstera: {
    'common_name': 'Monstera',
    'scientific_name': 'Monstera deliciosa',
    'health': {'status': 'fair', 'label': 'Needs attention'},
    'next_tasks': [
      {'task_type': 'watering', 'scheduled_date': _at(0)},
    ],
    'added_at': '2026-12-04T00:00:00Z',
  },
  _lily: {
    'common_name': 'Peace lily',
    'scientific_name': 'Spathiphyllum wallisii',
    'health': {'status': 'healthy', 'label': 'Healthy'},
    'next_tasks': [
      {'task_type': 'watering', 'scheduled_date': _at(-1)},
    ],
    'added_at': '2026-12-03T00:00:00Z',
  },
  _pothos: {
    'common_name': 'Epipremnum aureum ‘Marble Queen’',
    'scientific_name': 'Epipremnum aureum',
    'health': {'status': 'healthy', 'label': 'Healthy'},
    'next_tasks': [
      {'task_type': 'watering', 'scheduled_date': _at(3)},
    ],
    'added_at': '2026-12-02T00:00:00Z',
  },
  _snake: {
    'common_name': 'Snake plant',
    'scientific_name': 'Dracaena trifasciata ‘Laurentii’ (Sansevieria)',
    // An empty label: the chip must not invent one.
    'health': {'status': 'healthy', 'label': ''},
    'next_tasks': [
      {'task_type': 'watering', 'scheduled_date': _at(12)},
    ],
    'added_at': '2026-12-01T00:00:00Z',
  },
};

class _FakeApi extends ApiService {
  _FakeApi() : super(baseUrl: 'https://api.test/api/v1');

  @override
  void setAuthToken(String? token) {}

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    void Function(int sent, int total)? onSendProgress,
    Duration? receiveTimeout,
  }) async => Response(
    requestOptions: RequestOptions(path: path),
    statusCode: 200,
    data: const {'applied': 0, 'rejected': []},
  );
}

class _MemoryStore implements SeenRejectionsStore {
  List<String> ids = [];
  @override
  Future<List<String>> load() async => List.of(ids);
  @override
  Future<void> save(List<String> ids) async => this.ids = List.of(ids);
}

ScanJob _undecided(
  String id,
  String name, {
  DateTime? decideBy,
  ScanJobStatus status = ScanJobStatus.done,
}) => ScanJob(
  id: id,
  mode: ScanMode.diagnose,
  status: status,
  chargedAs: 'diagnose',
  result: ScanJobResult(
    plantName: name,
    scientificName: '$name sp.',
    confidence: 0.9,
    description: '',
    diagnosis: const ScanDiagnosis(state: 'healthy'),
  ),
  photos: const {},
  coverPhoto: null,
  createdAt: _now.subtract(const Duration(minutes: 10)),
  decision: ScanDecision.undecided,
  decideBy: decideBy ?? _now.add(const Duration(hours: 18)),
);

/// Records dismisses without the API.
class _FakeDecisions extends ScanDecisions {
  _FakeDecisions(super.ref, this.calls);

  final List<String> calls;

  @override
  Future<void> dismiss(String jobId) async => calls.add('dismiss:$jobId');
}

class _Rig {
  _Rig(this.db, this.store, this.tracker);

  final FakeFirebaseFirestore db;
  final _MemoryStore store;
  final FakeScanJobTracker tracker;

  /// How often the undecided list was fetched, what the next fetch returns
  /// instead of the pumped list (when set), and the decisions made.
  int undecidedFetches = 0;
  List<ScanJob>? nextUndecided;
  final decisions = <String>[];

  CollectionReference<Map<String, dynamic>> get actions =>
      db.collection('users').doc(_uid).collection('my_plants_actions');
}

Future<_Rig> _pumpScreen(
  WidgetTester tester, {
  List<ScanJob> undecided = const [],
  Object? undecidedError,
  ScanTrackerState tracker = const ScanTrackerState(),
  DateTime Function()? clock,
  String? uid = _uid,
  Future<void> Function(FakeFirebaseFirestore db)? seed,
  List<Override> extra = const [],
  double textScale = 1,
  Brightness brightness = Brightness.light,
  Size size = const Size(375, 812),
}) async {
  tester.view.physicalSize = size * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final db = FakeFirebaseFirestore();
  final user = db.collection('users').doc(_uid);
  for (final e in _mirror().entries) {
    await user.collection('my_plants').doc(e.key).set(e.value);
  }
  await seed?.call(db);
  final store = _MemoryStore();
  final rig = _Rig(db, store, FakeScanJobTracker(tracker));
  final router = GoRouter(
    initialLocation: AppRoutes.myPlants,
    routes: [
      GoRoute(
        path: AppRoutes.myPlants,
        builder: (_, _) => MyPlantsScreen(now: clock ?? () => _now),
      ),
      GoRoute(
        path: AppRoutes.camera,
        builder: (_, state) => Text('camera ${state.uri}'),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentUserIdProvider.overrideWithValue(uid),
        firebaseFirestoreProvider.overrideWithValue(db),
        apiServiceProvider.overrideWithValue(_FakeApi()),
        myPlantsClockProvider.overrideWithValue(() => _now),
        seenRejectionsStoreProvider.overrideWithValue(store),
        undecidedScansProvider.overrideWith((ref) async {
          rig.undecidedFetches++;
          if (undecidedError != null) throw undecidedError;
          return rig.nextUndecided ?? undecided;
        }),
        scanJobTrackerProvider.overrideWith(() => rig.tracker),
        scanDecisionsProvider.overrideWith(
          (ref) => _FakeDecisions(ref, rig.decisions),
        ),
        ...extra,
      ],
      child: MaterialApp.router(
        theme: AppTheme.build(brightness, AppDensity.cozy),
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    ),
  );
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
  return rig;
}

/// Scrolls the list until [finder] is built and on screen.
Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pump();
}

void main() {
  testWidgets('shows_needs_care_strip_with_late_label', (tester) async {
    await _pumpScreen(tester);

    expect(find.text('Needs care today'), findsOneWidget);
    expect(find.text('See all'), findsOneWidget);
    expect(find.text('Water 2 plants'), findsOneWidget);
    // Most late first, with the lateness named.
    expect(find.text('Peace lily (1 day late) · Monstera'), findsOneWidget);
    expect(find.text('Water · 1 day late'), findsOneWidget);
    expect(find.text('Water · due today'), findsOneWidget);
    expect(find.text('Watered'), findsNWidgets(2));
  });

  testWidgets('watered_writes_log_care_and_shows_pending', (tester) async {
    final rig = await _pumpScreen(tester);

    final row = find.ancestor(
      of: find.text('Water · 1 day late'),
      matching: find.byKey(const ValueKey('due-$_lily')),
    );
    expect(row, findsOneWidget);
    await tester.tap(find.descendant(of: row, matching: find.text('Watered')));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }

    final docs = (await rig.actions.get()).docs;
    expect(docs, hasLength(1));
    expect(docs.single['type'], 'log_care');
    expect(docs.single['payload'], {'plant': _lily, 'activity': 'watering'});
    expect(find.text('Watered ✓'), findsOneWidget);
    expect(find.text('Water 1 plant'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('Watered and Add photo are 44 pt targets', (tester) async {
    await _pumpScreen(tester, size: const Size(375, 2000));

    for (final key in [
      const ValueKey('watered-$_lily'),
      const ValueKey('add-photo-$_lily'),
    ]) {
      final box = tester.getSize(find.byKey(key));
      expect(box.width, greaterThanOrEqualTo(44), reason: '$key');
      expect(box.height, greaterThanOrEqualTo(44), reason: '$key');
    }
  });

  testWidgets('search_filters_by_scientific_name', (tester) async {
    await _pumpScreen(tester);

    await tester.enterText(find.byType(TextField), 'WALLISII');
    await tester.pump();

    expect(find.byType(PlantGridCard), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PlantGridCard),
        matching: find.text('Peace lily'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('badge_texts_today_late_in_days', (tester) async {
    await _pumpScreen(tester, size: const Size(375, 2000));

    Finder badge(String uuid, String text) => find.descendant(
      of: find.byKey(ValueKey('plant-$uuid')),
      matching: find.text(text),
    );
    expect(badge(_monstera, 'Today'), findsOneWidget);
    expect(badge(_lily, '1 day late'), findsOneWidget);
    expect(badge(_pothos, 'In 3 days'), findsOneWidget);
    expect(badge(_snake, 'In 12 days'), findsOneWidget);
    // Your plants, with the count.
    expect(find.text('Your plants'), findsOneWidget);
    expect(find.text('Scan a new plant'), findsOneWidget);
  });

  testWidgets('health chip shows the label and hides an empty one', (
    tester,
  ) async {
    await _pumpScreen(tester, size: const Size(375, 2000));

    expect(find.text('Needs attention'), findsOneWidget);
    expect(find.text('Healthy'), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('plant-$_snake')),
        matching: find.byKey(PlantGridCard.healthChipKey),
      ),
      findsNothing,
    );
  });

  testWidgets('no_photo_card_shows_add_photo', (tester) async {
    await _pumpScreen(tester, size: const Size(375, 2000));

    expect(find.text('Add photo'), findsNWidgets(4));
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('plant-$_lily')),
        matching: find.text('Add photo'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('camera ${cameraRescanPath(_lily)}'), findsOneWidget);
  });

  group('new_scans_hidden_when_none_or_all_pending_keep', () {
    testWidgets('none undecided: no section', (tester) async {
      await _pumpScreen(tester, size: const Size(375, 2400));
      expect(find.text('New scans'), findsNothing);
    });

    testWidgets('its keep is queued: no section', (tester) async {
      await _pumpScreen(
        tester,
        size: const Size(375, 2400),
        undecided: [_undecided('s1', 'Calathea orbifolia')],
        seed: (db) => db
            .collection('users')
            .doc(_uid)
            .collection('my_plants_actions')
            .doc('k1')
            .set({
              'type': 'keep_scan',
              'payload': {'scan': 's1'},
              'client_ts': Timestamp.fromDate(_now),
            }),
      );
      expect(find.text('New scans'), findsNothing);
      expect(find.byType(ShortScanCard), findsNothing);
    });

    testWidgets('undecided and not kept: shown', (tester) async {
      await _pumpScreen(
        tester,
        size: const Size(375, 2400),
        undecided: [_undecided('s2', 'Calathea orbifolia')],
      );
      expect(find.text('New scans'), findsOneWidget);
      expect(find.byType(ShortScanCard), findsOneWidget);
    });
  });

  testWidgets('opens_offline_from_cache', (tester) async {
    final plants = [
      for (final e in _mirror().entries)
        MyPlant.fromMirror({...e.value, 'uuid': e.key}),
    ];
    await _pumpScreen(
      tester,
      extra: [
        myPlantsProvider.overrideWithValue(
          AsyncData((plants, fromCache: true, hasPending: false)),
        ),
      ],
    );

    expect(find.text('Offline'), findsOneWidget);
    expect(find.byType(PlantGridCard), findsWidgets);
  });

  testWidgets('a pending action shows Syncing', (tester) async {
    await _pumpScreen(
      tester,
      seed: (db) => db
          .collection('users')
          .doc(_uid)
          .collection('my_plants_actions')
          .doc('a1')
          .set({
            'type': 'set_health',
            'payload': {'plant': _snake, 'status': 'thriving'},
            'client_ts': Timestamp.fromDate(_now),
          }),
    );

    expect(find.text('Syncing…'), findsOneWidget);
  });

  testWidgets('a rejection shows once and is acked when shown', (tester) async {
    final rig = await _pumpScreen(
      tester,
      seed: (db) => db
          .collection('users')
          .doc(_uid)
          .collection('my_plants_actions')
          .doc('r1')
          .set({
            'type': 'remove',
            'payload': {'plant': 'gone'},
            'client_ts': Timestamp.fromDate(_now),
            'status': 'rejected',
            'reason': 'plant_gone',
          }),
    );
    await tester.pump();

    expect(find.text('That plant was already removed.'), findsOneWidget);
    expect(rig.store.ids, ['r1']);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('two rejections show in turn, each acked only as it shows', (
    tester,
  ) async {
    final rig = await _pumpScreen(
      tester,
      seed: (db) async {
        final actions = db
            .collection('users')
            .doc(_uid)
            .collection('my_plants_actions');
        await actions.doc('r1').set({
          'type': 'remove',
          'payload': {'plant': 'gone'},
          'client_ts': Timestamp.fromDate(_now),
          'status': 'rejected',
          'reason': 'plant_gone',
        });
        await actions.doc('r2').set({
          'type': 'dismiss_scan',
          'payload': {'scan': 's9'},
          'client_ts': Timestamp.fromDate(_now.add(const Duration(minutes: 1))),
          'status': 'rejected',
          'reason': 'scan_not_found',
        });
      },
    );
    await tester.pump();

    expect(find.text('That plant was already removed.'), findsOneWidget);
    expect(rig.store.ids, ['r1'], reason: 'the second waits, unacked');

    // The first SnackBar enters, times out (4 s) and leaves; the second
    // takes its place.
    for (var i = 0; i < 7; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(find.text('That scan is no longer available.'), findsOneWidget);
    expect(rig.store.ids, ['r1', 'r2']);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('an empty mirror keeps the existing empty state', (tester) async {
    await _pumpScreen(
      tester,
      extra: [
        myPlantsProvider.overrideWithValue(
          const AsyncData((<MyPlant>[], fromCache: false, hasPending: false)),
        ),
      ],
    );

    expect(find.text('No plants yet'), findsOneWidget);
    expect(find.text('Needs care today'), findsNothing);
  });

  testWidgets('text_scale_1_5_no_overflow', (tester) async {
    await _pumpScreen(
      tester,
      textScale: 1.5,
      undecided: [_undecided('s3', 'Calathea orbifolia')],
    );
    expect(tester.takeException(), isNull);

    await _scrollTo(tester, find.text('Scan a new plant'));
    expect(tester.takeException(), isNull);
    await _scrollTo(tester, find.byType(ShortScanCard));
    expect(tester.takeException(), isNull);
  });

  testWidgets('dark theme renders without errors', (tester) async {
    await _pumpScreen(tester, brightness: Brightness.dark);
    expect(tester.takeException(), isNull);
    expect(find.text('Water 2 plants'), findsOneWidget);
  });

  // ---- Rejections that meet a busy or cleared messenger (review fix 1) ----

  Map<String, dynamic> rejected(String plant, {int minute = 0}) => {
    'type': 'remove',
    'payload': {'plant': plant},
    'client_ts': Timestamp.fromDate(_now.add(Duration(minutes: minute))),
    'status': 'rejected',
    'reason': 'plant_gone',
  };

  ScaffoldMessengerState messengerOf(WidgetTester tester) =>
      ScaffoldMessenger.of(tester.element(find.byType(MyPlantsScreen)));

  Future<void> pumpFor(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  testWidgets('a rejection behind another SnackBar is acked only when it '
      'shows', (tester) async {
    final rig = await _pumpScreen(tester);
    messengerOf(tester).showSnackBar(const SnackBar(content: Text('Saved.')));
    await tester.pump();

    await rig.actions.doc('r1').set(rejected('gone'));
    await tester.pump();
    await tester.pump();

    expect(find.text('Saved.'), findsOneWidget);
    expect(find.text('That plant was already removed.'), findsNothing);
    expect(rig.store.ids, isEmpty, reason: 'queued, not shown');

    await pumpFor(tester, 7);

    expect(find.text('That plant was already removed.'), findsOneWidget);
    expect(rig.store.ids, ['r1']);
    await pumpFor(tester, 10);
  });

  testWidgets('a rejection dropped by clearSnackBars stays unseen and shows '
      'later', (tester) async {
    final rig = await _pumpScreen(tester);
    messengerOf(
      tester,
    ).showSnackBar(const SnackBar(content: Text('Conflict'), persist: true));
    await tester.pump();

    await rig.actions.doc('r1').set(rejected('gone'));
    await tester.pump();
    await tester.pump();
    // As main.dart does when an auth error replaces its SnackBar.
    messengerOf(tester).clearSnackBars();
    await pumpFor(tester, 2);

    expect(find.text('That plant was already removed.'), findsNothing);
    expect(rig.store.ids, isEmpty, reason: 'dropped, never shown');

    // The waiting notices change: the dropped one is sent again, and the
    // screen is not stuck waiting for it.
    await rig.actions.doc('r2').set(rejected('also-gone', minute: 1));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('That plant was already removed.'), findsOneWidget);
    expect(rig.store.ids, ['r1']);

    await pumpFor(tester, 7);
    expect(rig.store.ids, ['r1', 'r2'], reason: 'the next one follows');
    await pumpFor(tester, 10);
  });

  // ---- The badge while offline with queued changes (review fix 2) ----

  testWidgets('offline with pending changes says Offline and shows the '
      'changes', (tester) async {
    await _pumpScreen(
      tester,
      size: const Size(375, 2400),
      seed: (db) async {
        final actions = db
            .collection('users')
            .doc(_uid)
            .collection('my_plants_actions');
        await actions.doc('a1').set({
          'type': 'remove',
          'payload': {'plant': _snake},
          'client_ts': Timestamp.fromDate(_now),
        });
        await actions.doc('a2').set({
          'type': 'log_care',
          'payload': {'plant': _lily, 'activity': 'watering'},
          'client_ts': Timestamp.fromDate(_now),
        });
      },
      extra: [
        myPlantsMirrorProvider.overrideWith(
          (ref) => ref
              .watch(myPlantsRepositoryProvider)
              .watchPlants(_uid)
              .map((m) => MirrorSnapshot(plants: m.plants, fromCache: true)),
        ),
      ],
    );

    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('Syncing…'), findsNothing);
    expect(find.text('Snake plant'), findsNothing, reason: 'removal shown');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('plant-$_lily')),
        matching: find.text('Watered'),
      ),
      findsOneWidget,
      reason: 'watering shown',
    );
  });

  // ---- Ported from the deleted collection_screen_test (review fix 3) ----

  const tall = Size(375, 2400);

  testWidgets('hides an undecided card whose decide_by passed', (tester) async {
    await _pumpScreen(
      tester,
      size: tall,
      undecided: [
        _undecided(
          'gone',
          'Fern',
          decideBy: _now.subtract(const Duration(minutes: 1)),
        ),
        _undecided('live', 'Pothos'),
      ],
    );

    expect(find.byType(ShortScanCard), findsOneWidget);
    expect(find.text('Pothos'), findsOneWidget);
    expect(find.text('Fern'), findsNothing);
  });

  testWidgets('the minute tick drops a card once its time runs out', (
    tester,
  ) async {
    var at = _now;
    await _pumpScreen(
      tester,
      size: tall,
      clock: () => at,
      undecided: [
        _undecided(
          'soon',
          'Fern',
          decideBy: _now.add(const Duration(seconds: 90)),
        ),
      ],
    );
    expect(find.text('Deletes in 1 min'), findsOneWidget);

    at = _now.add(const Duration(minutes: 2));
    await tester.pump(const Duration(minutes: 1));

    expect(find.byType(ShortScanCard), findsNothing);
    expect(find.text('New scans'), findsNothing);
  });

  testWidgets('pull to refresh refetches the undecided list', (tester) async {
    final rig = await _pumpScreen(tester, size: tall);
    expect(rig.undecidedFetches, 1);
    expect(find.byType(ShortScanCard), findsNothing);

    rig.nextUndecided = [_undecided('fresh', 'Pothos')];
    // Past a quarter of this tall view, so the indicator triggers.
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, 900),
      1000,
    );
    await tester.pumpAndSettle();

    expect(rig.undecidedFetches, 2);
    expect(find.text('Pothos'), findsOneWidget);
  });

  testWidgets('an undecided-list error still shows the grid', (tester) async {
    await _pumpScreen(tester, size: tall, undecidedError: Exception('offline'));

    expect(find.byType(ShortScanCard), findsNothing);
    expect(find.text('New scans'), findsNothing);
    expect(find.byType(PlantGridCard), findsNWidgets(4));
  });

  testWidgets('Dismiss on a card dismisses it and clears its pill', (
    tester,
  ) async {
    final job = _undecided('deg', 'Fern');
    final rig = await _pumpScreen(
      tester,
      size: tall,
      undecided: [job],
      tracker: ScanTrackerState(phase: TrackerPhase.ready, job: job),
    );

    await tester.tap(find.byKey(ShortScanCard.dismissKey));
    await tester.pump();

    expect(rig.decisions, ['dismiss:deg']);
    expect(rig.tracker.calls, contains('dismiss'));
  });

  testWidgets('a degraded tracked scan offers Try again', (tester) async {
    final job = _undecided('deg', 'Fern', status: ScanJobStatus.degraded);
    final rig = await _pumpScreen(
      tester,
      size: tall,
      undecided: [job, _undecided('other', 'Pothos')],
      tracker: ScanTrackerState(
        phase: TrackerPhase.ready,
        job: job,
        lastCapture: fakeCapture,
      ),
    );

    expect(find.byKey(ShortScanCard.tryAgainKey), findsOneWidget);
    await tester.tap(find.byKey(ShortScanCard.tryAgainKey));
    await tester.pump();
    expect(rig.tracker.calls, contains('retry'));
  });

  testWidgets('signed-out users see a sign-in prompt', (tester) async {
    await _pumpScreen(tester, uid: null);

    expect(find.text('Sign in to see your plants'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.byType(PlantGridCard), findsNothing);
  });

  testWidgets('an unverified account is told to verify, not to check its '
      'connection', (tester) async {
    // firestore.rules refuse a sign-in whose email is not verified (todo 707).
    await _pumpScreen(
      tester,
      extra: [
        myPlantsProvider.overrideWithValue(
          AsyncError(
            FirebaseException(
              plugin: 'cloud_firestore',
              code: 'permission-denied',
            ),
            StackTrace.empty,
          ),
        ),
      ],
    );

    expect(find.text('Verify your email to see your plants'), findsOneWidget);
    expect(find.text("Couldn't load your plants"), findsNothing);
  });

  testWidgets('any other load error keeps the connection message', (
    tester,
  ) async {
    await _pumpScreen(
      tester,
      extra: [
        myPlantsProvider.overrideWithValue(
          AsyncError(
            FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
            StackTrace.empty,
          ),
        ),
      ],
    );

    expect(find.text("Couldn't load your plants"), findsOneWidget);
    expect(find.text('Verify your email to see your plants'), findsNothing);
  });
}
