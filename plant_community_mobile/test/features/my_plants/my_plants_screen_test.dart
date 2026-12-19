import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_mirror.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/screens/my_plants_screen.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/due_row.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/plant_tile.dart';
import 'package:plant_community_mobile/features/scan/capture_steps.dart';
import 'package:plant_community_mobile/features/scan/scan_decisions.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/features/scan/scan_job_tracker.dart';
import 'package:plant_community_mobile/features/scan/widgets/short_scan_card.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../scan/fake_scan_job_tracker.dart';
import 'support/my_plants_test_support.dart';

const _snakeId = '5c6d7e8f-9a0b-4c1d-8e2f-3a4b5c6d7e8f';

/// The phone's clock in every test: 09:00 local on Dec 18. Due dates are
/// built in local time too, so the day maths holds in any time zone.
final _morning = DateTime(2026, 12, 18, 9);

String _iso(DateTime local) => local.toUtc().toIso8601String();

Map<String, dynamic> _task(String type, DateTime local) => {
  'task_type': type,
  'scheduled_date': _iso(local),
};

/// Monstera: water due today. Pothos: water due yesterday (1 day late).
/// Snake plant: water in 5 days. None has a photo (no network in tests).
List<Map<String, dynamic>> _threePlants() => [
  mirrorDoc(
    photoUrl: null,
    nextTasks: [_task('watering', DateTime(2026, 12, 18, 17))],
  ),
  mirrorDoc(
    uuid: pothosId,
    commonName: 'Pothos',
    scientificName: 'Epipremnum aureum',
    photoUrl: null,
    addedAt: '2026-11-03T09:30:00Z',
    nextTasks: [_task('watering', DateTime(2026, 12, 17, 17))],
  ),
  mirrorDoc(
    uuid: _snakeId,
    commonName: 'Snake plant',
    scientificName: 'Dracaena trifasciata',
    photoUrl: null,
    addedAt: '2026-11-04T09:30:00Z',
    nextTasks: [_task('watering', DateTime(2026, 12, 23, 17))],
  ),
];

/// Records dismiss without the API.
class _FakeDecisions extends ScanDecisions {
  _FakeDecisions(super.ref);

  @override
  Future<void> dismiss(String jobId) async => _calls.add('dismiss:$jobId');
}

var _calls = <String>[];
var _undecidedFetches = 0;
List<ScanJob>? _nextUndecided;

ScanJob _undecided(
  String id,
  String name, {
  required DateTime createdAt,
  DateTime? decideBy,
  ScanJobStatus status = ScanJobStatus.done,
  ScanPlantRef? plant,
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
  createdAt: createdAt,
  decision: ScanDecision.undecided,
  decideBy: decideBy ?? _morning.add(const Duration(hours: 18)),
  plant: plant,
);

/// A pumped My Plants tab on a fake Firestore, with a settable clock.
class _Rig {
  _Rig(this.tester);

  final WidgetTester tester;
  final firestore = FakeFirebaseFirestore();
  final api = FlushApi();
  DateTime clock = _morning;
  late FakeScanJobTracker tracker;

  ProviderContainer get container => ProviderScope.containerOf(
    tester.element(find.byType(MyPlantsScreen)),
    listen: false,
  );

  Future<void> pump({
    List<Map<String, dynamic>> plants = const [],
    List<ScanJob> undecided = const [],
    Object? undecidedError,
    ScanTrackerState trackerState = const ScanTrackerState(),
    String? signedIn = uid,
    List<Override> extra = const [],
    Size size = const Size(375, 2400),
    double textScale = 1,
  }) async {
    SharedPreferences.setMockInitialValues({});
    _calls = <String>[];
    _undecidedFetches = 0;
    _nextUndecided = null;
    for (final p in plants) {
      await firestore
          .collection('users')
          .doc(uid)
          .collection('my_plants')
          .doc(p['uuid'] as String)
          .set(p);
    }
    tracker = FakeScanJobTracker(trackerState);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final router = GoRouter(
      initialLocation: AppRoutes.collection,
      routes: [
        GoRoute(
          path: AppRoutes.collection,
          builder: (_, _) => MyPlantsScreen(now: () => clock),
        ),
        GoRoute(
          path: AppRoutes.careList,
          builder: (_, _) => const Text('care list page'),
        ),
        GoRoute(
          path: AppRoutes.myPlant,
          builder: (_, s) => Text('plant page ${s.pathParameters['uuid']}'),
        ),
        GoRoute(
          path: AppRoutes.camera,
          builder: (_, _) => const Text('camera page'),
        ),
        GoRoute(
          path: AppRoutes.login,
          builder: (_, _) => const Text('login page'),
        ),
        GoRoute(
          path: AppRoutes.garden,
          builder: (_, _) => const Text('garden page'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserIdProvider.overrideWithValue(signedIn),
          firebaseFirestoreProvider.overrideWithValue(firestore),
          apiServiceProvider.overrideWithValue(api),
          myPlantsClockProvider.overrideWithValue(() => clock),
          undecidedScansProvider.overrideWith((ref) async {
            _undecidedFetches++;
            if (undecidedError != null) throw undecidedError;
            return _nextUndecided ?? undecided;
          }),
          scanJobTrackerProvider.overrideWith(() => tracker),
          scanDecisionsProvider.overrideWith(_FakeDecisions.new),
          ...extra,
        ],
        child: MaterialApp.router(
          theme: AppTheme.build(Brightness.light, AppDensity.cozy),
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
    await settle(tester);
  }

  Future<List<Map<String, dynamic>>> actionDocs() async => [
    for (final d
        in (await firestore
                .collection('users')
                .doc(uid)
                .collection('my_plants_actions')
                .get())
            .docs)
      d.data(),
  ];
}

Override _mirrorOf(Stream<MirrorSnapshot> stream) =>
    myPlantsMirrorProvider(uid).overrideWith((ref) => stream);

void main() {
  testWidgets('the grid shows every mirror plant and the scan tile', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    expect(find.byType(PlantTile), findsNWidgets(3));
    for (final name in ['Monstera', 'Pothos', 'Snake plant']) {
      expect(
        find.descendant(of: find.byType(PlantTile), matching: find.text(name)),
        findsOneWidget,
      );
    }
    expect(find.text('Dracaena trifasciata'), findsOneWidget);
    expect(find.text('Needs attention'), findsNWidgets(3));
    expect(find.text('In 5 days'), findsOneWidget, reason: 'water badge');
    expect(find.text('Scan a new plant'), findsOneWidget);
    expect(find.text('Your plants'), findsOneWidget);

    await tester.tap(find.text('Scan a new plant'));
    await tester.pumpAndSettle();
    expect(find.text('camera page'), findsOneWidget);
  });

  testWidgets('with no plants, "Other care tasks" still reaches the Garden', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump();
    expect(find.text('No plants yet'), findsOneWidget);

    final entry = find.widgetWithText(TextButton, 'Other care tasks');
    expect(entry, findsOneWidget);
    expect(tester.getSize(entry).height, greaterThanOrEqualTo(44));
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.text('garden page'), findsOneWidget);
  });

  testWidgets('tapping a tile opens /my-plants/<uuid>', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    expect(PlantTile.morphKeyFor(_snakeId).currentContext, isNotNull);
    expect(PlantTile.photoKeyFor(_snakeId).currentContext, isNotNull);
    await tester.tap(find.byKey(PlantTile.morphKeyFor(_snakeId)));
    await tester.pumpAndSettle();
    expect(find.text('plant page $_snakeId'), findsOneWidget);
  });

  testWidgets('search filters the grid on common or scientific name', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    await tester.enterText(find.byType(TextField), 'MONST');
    await tester.pump();
    expect(find.byType(PlantTile), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PlantTile),
        matching: find.text('Monstera'),
      ),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField), 'dracaena');
    await tester.pump();
    expect(find.byType(PlantTile), findsOneWidget);
    expect(find.text('Dracaena trifasciata'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'cactus');
    await tester.pump();
    expect(find.byType(PlantTile), findsNothing);
    expect(find.text('No plants match “cactus”'), findsOneWidget);
  });

  testWidgets('Needs care today lists exactly the due plants', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    expect(find.text('Needs care today'), findsOneWidget);
    expect(find.byType(DueRow), findsNWidgets(2));
    expect(find.text('Water · due today'), findsOneWidget);
    expect(find.text('Water · 1 day late'), findsOneWidget);
    expect(find.text('Water 2 plants'), findsOneWidget);
    // Oldest due first, as the view orders them.
    expect(find.text('Pothos (1 day late) · Monstera'), findsOneWidget);

    await tester.tap(find.text('Water 2 plants'));
    await tester.pumpAndSettle();
    expect(find.text('care list page'), findsOneWidget);
  });

  testWidgets('nothing due hides Needs care today', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_threePlants()[2]]);
    expect(find.text('Needs care today'), findsNothing);
    expect(find.byType(DueRow), findsNothing);
  });

  testWidgets('a fertilizing task adds a Fertilize line and a Fed button', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: [
        mirrorDoc(
          photoUrl: null,
          nextTasks: [
            _task('watering', DateTime(2026, 12, 18, 17)),
            _task('fertilizing', DateTime(2026, 12, 18, 17)),
          ],
        ),
      ],
    );
    expect(find.text('Water 1 plant'), findsOneWidget);
    expect(find.text('Fertilize · Monstera'), findsOneWidget);
    expect(find.text('Fed'), findsOneWidget);
  });

  testWidgets('Watered sends log_care after the undo window', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    await tester.tap(find.byKey(DueRow.doneKeyFor(pothosId, 'watering')));
    await settle(tester);
    expect(find.text('Watered Pothos'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    // The overlay shows it at once: Pothos leaves Needs care today.
    expect(find.byType(DueRow), findsOneWidget);
    expect(await rig.actionDocs(), isEmpty, reason: 'held for the undo');

    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['type'], 'log_care');
    expect(doc['payload'], {'plant': pothosId, 'activity': 'watering'});
    // The snackbar leaves with the window: its exit animation only, well
    // before the SDK's own timer (started after the entry) would fire.
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Watered Pothos'), findsNothing);
    expect(find.text('Undo'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Watered is one semantics node a screen reader can activate', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    final watered = find.byKey(DueRow.doneKeyFor(pothosId, 'watering'));
    final node = tester.getSemantics(watered);
    expect(node.label, 'Watered: Pothos');
    expect(node.childrenCount, 0);
    tester.semantics.tap(find.semantics.byLabel('Watered: Pothos'));
    await settle(tester);
    expect(find.text('Watered Pothos'), findsOneWidget);
    expect(find.byType(DueRow), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    handle.dispose();
  });

  testWidgets('tile, scan tile and care summary carry a semantics tap', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    for (final label in [
      RegExp(r'^Water 2 plants\.'),
      RegExp(r'^Scan a new plant$'),
      RegExp(r'^Snake plant'),
    ]) {
      final node = tester.getSemantics(find.bySemanticsLabel(label));
      expect(node.childrenCount, 0, reason: '$label');
      expect(
        node.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
        reason: '$label',
      );
    }
    handle.dispose();
  });

  testWidgets('Undo on the snackbar sends nothing', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    await tester.tap(find.byKey(DueRow.doneKeyFor(monsteraId, 'watering')));
    await settle(tester);
    expect(find.byType(DueRow), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(find.byType(DueRow), findsNWidgets(2), reason: 'back in the list');

    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(await rig.actionDocs(), isEmpty);
  });

  testWidgets('a re-scan undecided card reads "Re-scan of Monstera"', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: _threePlants(),
      undecided: [
        _undecided(
          'rescan',
          'Monstera deliciosa',
          createdAt: _morning,
          plant: const ScanPlantRef(uuid: monsteraId, isActive: true),
        ),
        _undecided('fresh', 'Calathea', createdAt: _morning),
      ],
    );
    expect(find.text('New scans'), findsOneWidget);
    expect(find.text('Re-scan of Monstera'), findsOneWidget);
    expect(find.text('Calathea'), findsOneWidget);
  });

  testWidgets('a re-scan of a removed or unknown plant reads as a new scan', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: _threePlants(),
      undecided: [
        _undecided(
          'removed',
          'Monstera deliciosa',
          createdAt: _morning,
          plant: const ScanPlantRef(uuid: monsteraId, isActive: false),
        ),
        _undecided(
          'unknown',
          'Calathea',
          createdAt: _morning,
          plant: const ScanPlantRef(uuid: 'not-in-mirror', isActive: true),
        ),
      ],
    );
    expect(find.textContaining('Re-scan of'), findsNothing);
    for (final name in ['Monstera deliciosa', 'Calathea']) {
      expect(
        find.descendant(
          of: find.byType(ShortScanCard),
          matching: find.text(name),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('removing a plant through an overlay hides its tile', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());
    expect(find.byType(PlantTile), findsNWidgets(3));

    rig.container
        .read(myPlantsOutboxProvider)
        .send(const RemovePlant(plant: _snakeId));
    await settle(tester);
    expect(find.byType(PlantTile), findsNWidgets(2));
    expect(find.text('Snake plant'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a rejected action shows its notice once, then dismisses it', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants());

    await rig.firestore
        .collection('users')
        .doc(uid)
        .collection('my_plants_actions')
        .doc('a1')
        .set({
          'type': 'remove',
          'payload': {'plant': monsteraId},
          'client_ts': DateTime.utc(2026, 12, 18),
          'status': 'rejected',
          'reason': 'plant_gone',
        });
    await settle(tester);
    expect(
      find.text("That plant was removed, so the change wasn't saved."),
      findsOneWidget,
    );
    final container = rig.container;
    await settle(tester);
    expect(
      container.read(myPlantsPendingProvider).rejections,
      isEmpty,
      reason: 'dismissed once shown',
    );
  });

  testWidgets('the day buckets move on at local midnight', (tester) async {
    final rig = _Rig(tester);
    rig.clock = DateTime(2026, 12, 18, 23, 59);
    await rig.pump(
      plants: [
        mirrorDoc(
          photoUrl: null,
          nextTasks: [_task('watering', DateTime(2026, 12, 18, 23, 30))],
        ),
      ],
    );
    expect(find.text('Water · due today'), findsOneWidget);

    rig.clock = DateTime(2026, 12, 19, 0, 1);
    await tester.pump(const Duration(minutes: 2));
    await settle(tester);
    expect(find.text('Water · 1 day late'), findsOneWidget);
    expect(find.text('Water · due today'), findsNothing);
  });

  testWidgets('the day buckets are rebuilt when the app resumes', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_threePlants()[0]]);
    expect(find.text('Water · due today'), findsOneWidget);

    rig.clock = DateTime(2026, 12, 19, 8);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(find.text('Water · 1 day late'), findsOneWidget);
  });

  group('moved from the old collection screen', () {
    testWidgets('undecided cards show newest first with the countdown', (
      tester,
    ) async {
      final rig = _Rig(tester);
      await rig.pump(
        plants: _threePlants(),
        undecided: [
          _undecided(
            'old',
            'Fern',
            createdAt: _morning.subtract(const Duration(hours: 3)),
          ),
          _undecided(
            'new',
            'Calathea',
            createdAt: _morning.subtract(const Duration(hours: 1)),
          ),
        ],
      );
      expect(find.byType(ShortScanCard), findsNWidgets(2));
      expect(find.text('Deletes in 18 h'), findsNWidgets(2));
      expect(
        tester.getTopLeft(find.text('Calathea')).dy,
        lessThan(tester.getTopLeft(find.text('Fern')).dy),
      );
    });

    testWidgets('hides an undecided card whose decide_by passed', (
      tester,
    ) async {
      final rig = _Rig(tester);
      await rig.pump(
        undecided: [
          _undecided(
            'gone',
            'Fern',
            createdAt: _morning.subtract(const Duration(days: 1)),
            decideBy: _morning.subtract(const Duration(minutes: 1)),
          ),
          _undecided('live', 'Calathea', createdAt: _morning),
        ],
      );
      expect(find.byType(ShortScanCard), findsOneWidget);
      expect(find.text('Fern'), findsNothing);
      expect(find.text('No plants yet'), findsNothing);
    });

    testWidgets('the minute tick drops a card once its time runs out', (
      tester,
    ) async {
      final rig = _Rig(tester);
      await rig.pump(
        undecided: [
          _undecided(
            'soon',
            'Fern',
            createdAt: _morning,
            decideBy: _morning.add(const Duration(seconds: 90)),
          ),
        ],
      );
      expect(find.text('Deletes in 1 min'), findsOneWidget);

      rig.clock = _morning.add(const Duration(minutes: 2));
      await tester.pump(const Duration(minutes: 1));
      await settle(tester);
      expect(find.byType(ShortScanCard), findsNothing);
      expect(find.text('No plants yet'), findsOneWidget);
    });

    testWidgets('pull to refresh refetches the undecided list and flushes', (
      tester,
    ) async {
      final rig = _Rig(tester);
      await rig.pump(plants: _threePlants(), size: const Size(375, 812));
      expect(_undecidedFetches, 1);
      final flushesBefore = rig.api.flushes;

      _nextUndecided = [_undecided('fresh', 'Calathea', createdAt: _morning)];
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 400),
        1000,
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);

      expect(_undecidedFetches, 2);
      await tester.scrollUntilVisible(
        find.text('Calathea'),
        300,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Calathea'), findsOneWidget);
      expect(rig.api.flushes, flushesBefore + 1);
    });

    testWidgets('an undecided list error still shows the grid', (tester) async {
      final rig = _Rig(tester);
      await rig.pump(
        plants: _threePlants(),
        undecidedError: Exception('offline'),
      );
      expect(find.byType(ShortScanCard), findsNothing);
      expect(find.byType(PlantTile), findsNWidgets(3));
    });

    testWidgets('a degraded tracked scan offers Try again', (tester) async {
      final job = _undecided(
        'deg',
        'Fern',
        createdAt: _morning,
        status: ScanJobStatus.degraded,
      );
      final rig = _Rig(tester);
      await rig.pump(
        undecided: [job],
        trackerState: ScanTrackerState(
          phase: TrackerPhase.ready,
          job: job,
          lastCapture: fakeCapture,
        ),
      );
      await tester.tap(find.byKey(ShortScanCard.tryAgainKey));
      await tester.pump();
      expect(rig.tracker.calls, contains('retry'));
    });

    testWidgets('Dismiss on a card dismisses it and clears its pill', (
      tester,
    ) async {
      final job = _undecided('deg', 'Fern', createdAt: _morning);
      final rig = _Rig(tester);
      await rig.pump(
        undecided: [job],
        trackerState: ScanTrackerState(phase: TrackerPhase.ready, job: job),
      );
      await tester.tap(find.byKey(ShortScanCard.dismissKey));
      await tester.pump();
      expect(_calls, ['dismiss:deg']);
      expect(rig.tracker.calls, contains('dismiss'));
    });

    testWidgets('signed-out users see a sign-in prompt', (tester) async {
      final rig = _Rig(tester);
      await rig.pump(signedIn: null);
      expect(find.text('Sign in to see your plants'), findsOneWidget);
      await tester.tap(find.text('Sign in'));
      await tester.pumpAndSettle();
      expect(find.text('login page'), findsOneWidget);
    });

    testWidgets('an unverified account is told to verify its email', (
      tester,
    ) async {
      final rig = _Rig(tester);
      await rig.pump(
        extra: [
          _mirrorOf(
            Stream.error(
              FirebaseException(
                plugin: 'cloud_firestore',
                code: 'permission-denied',
              ),
            ),
          ),
        ],
      );
      expect(find.text('Verify your email to see your plants'), findsOne);
      expect(find.text("Couldn't load your plants"), findsNothing);
    });

    testWidgets('any other stream error keeps the connection message', (
      tester,
    ) async {
      final rig = _Rig(tester);
      await rig.pump(
        extra: [
          _mirrorOf(
            Stream.error(
              FirebaseException(plugin: 'cloud_firestore', code: 'unavailable'),
            ),
          ),
        ],
      );
      expect(find.text("Couldn't load your plants"), findsOne);
    });

    testWidgets('an empty mirror shows the empty state', (tester) async {
      final rig = _Rig(tester);
      await rig.pump();
      expect(find.text('No plants yet'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('a cached mirror shows the Offline badge', (tester) async {
      final rig = _Rig(tester);
      await rig.pump(
        extra: [
          _mirrorOf(
            Stream.value(
              MirrorSnapshot(
                plants: [MyPlant.fromMirror(monsteraId, mirrorDoc())],
                isFromCache: true,
              ),
            ),
          ),
        ],
      );
      expect(find.text('Offline'), findsOneWidget);
    });
  });

  testWidgets('a word that would break mid-word drops the grid to one column', (
    tester,
  ) async {
    // 375 pt at the largest iOS text size: "Needs attention" and the
    // names no longer fit two to a row, so every tile is full width.
    final rig = _Rig(tester);
    await rig.pump(
      plants: _threePlants(),
      size: const Size(375, 8000),
      textScale: 3.1,
    );
    final tiles = find.byType(PlantTile);
    expect(tiles, findsNWidgets(3));
    final first = tester.getRect(tiles.at(0));
    final second = tester.getRect(tiles.at(1));
    expect(second.top, greaterThan(first.bottom), reason: 'stacked');
    expect(first.width, greaterThan(300));
  });

  testWidgets('at the default text size the grid has two columns', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _threePlants(), size: const Size(375, 4000));
    final tiles = find.byType(PlantTile);
    final first = tester.getRect(tiles.at(0));
    final second = tester.getRect(tiles.at(1));
    expect(second.top, first.top, reason: 'side by side');
    expect(second.left, greaterThan(first.right));
  });

  testWidgets('text scale 2.0 does not overflow', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: [
        ..._threePlants(),
        mirrorDoc(
          uuid: '1b2c3d4e-5f6a-4b7c-8d9e-0f1a2b3c4d5e',
          commonName: "Epipremnum aureum 'Marble Queen'",
          scientificName: "Dracaena trifasciata 'Laurentii' (Sansevieria)",
          photoUrl: null,
          addedAt: '2026-11-05T09:30:00Z',
          nextTasks: [
            _task('watering', DateTime(2026, 12, 16, 17)),
            _task('fertilizing', DateTime(2026, 12, 18, 17)),
          ],
        ),
      ],
      undecided: [
        _undecided(
          'rescan',
          'Monstera deliciosa',
          createdAt: _morning,
          plant: const ScanPlantRef(uuid: monsteraId, isActive: true),
        ),
      ],
      size: const Size(375, 6000),
      textScale: 2,
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(PlantTile), findsNWidgets(4));
    expect(find.text('Re-scan of Monstera'), findsOneWidget);
  });
}
