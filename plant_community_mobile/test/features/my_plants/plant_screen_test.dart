import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/screens/my_plants_screen.dart';
import 'package:plant_community_mobile/features/my_plants/screens/plant_screen.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/health_chip.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/health_history_strip.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/health_sheet.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/interval_stepper.dart';
import 'package:plant_community_mobile/features/scan/scan_decisions.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';
import 'package:plant_community_mobile/shared/widgets/api_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/private_photo_cache.dart';
import 'support/my_plants_test_support.dart';

/// The phone's clock: 09:00 local on Dec 18. Dates are built in local time
/// so the labels hold in any time zone.
final _morning = DateTime(2026, 12, 18, 9);

String _iso(DateTime local) => local.toUtc().toIso8601String();

const _scanA = '0b1c2d3e-4f5a-4b6c-9d7e-8f9a0b1c2d3e';
const _rescan = '2d3e4f5a-6b7c-4d8e-9f0a-1b2c3d4e5f6a';

/// The Monstera with everything: due water today, a scan and a hand entry
/// in its history, a re-scan waiting for keep or dismiss.
Map<String, dynamic> _monstera({
  bool withConditions = true,
  int? wateringDays = 7,
  int? fertilizingDays = 30,
  List<Map<String, dynamic>>? pendingRescans,
}) {
  final doc = mirrorDoc(
    photoUrl: null,
    withConditions: withConditions,
    wateringDays: wateringDays,
    fertilizingDays: fertilizingDays,
    nextTasks: [
      {
        'task_type': 'watering',
        'scheduled_date': _iso(DateTime(2026, 12, 18, 17)),
      },
      {
        'task_type': 'fertilizing',
        'scheduled_date': _iso(DateTime(2026, 12, 30, 17)),
      },
    ],
    recentCare: [
      {
        'uuid': '9e8d7c6b-5a4f-4e3d-8c2b-1a0f9e8d7c6b',
        'activity_type': 'watering',
        'notes': '',
        'log_date': _iso(DateTime(2026, 12, 11, 8)),
      },
    ],
    pendingRescans:
        pendingRescans ??
        [
          {'scan_uuid': _rescan, 'created_at': _iso(_morning)},
        ],
  );
  doc['health'] = {
    'status': 'fair',
    'label': 'Needs attention',
    'source': 'scan',
    'summary': 'Last scan found leaf yellowing, likely from overwatering.',
    'updated_at': _iso(DateTime(2026, 12, 3, 12)),
  };
  doc['health_history'] = [
    {
      'scan_uuid': _scanA,
      'finished_at': _iso(DateTime(2026, 12, 3, 12)),
      'status': 'fair',
      'label': 'Needs attention',
      'summary': 'Leaf yellowing',
      'source': 'scan',
    },
    {
      'scan_uuid': null,
      'finished_at': _iso(DateTime(2026, 11, 20, 10)),
      'status': 'healthy',
      'summary': '',
      'source': 'manual',
    },
  ];
  return doc;
}

/// An API with a token, so scan photos take [ApiImage]'s private path (the
/// fake store, which never loads).
class _Api extends FlushApi {
  _Api() {
    replaceAuthToken('token');
  }
}

/// A private-photo store where every photo fails to load (a 404).
class _FailingCache extends FakePhotoCache {
  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => Stream.error(HttpExceptionWithStatus(404, 'not found'));
}

class _Rig {
  _Rig(this.tester);

  final WidgetTester tester;
  final firestore = FakeFirebaseFirestore();
  final api = _Api();
  late FakePhotoCache cache;

  /// Pumps the tab at `/collection` and pushes `/my-plants/<uuid>` over it
  /// (the tab stays mounted, as in the app).
  Future<void> pump({
    List<Map<String, dynamic>> plants = const [],
    String uuid = monsteraId,
    bool withTab = false,
    Size size = const Size(375, 6000),
    double textScale = 1,
    List<String> stored = const [],
    FakePhotoCache? photoCache,
    List<Override> overrides = const [],
    bool settlePage = true,
  }) async {
    SharedPreferences.setMockInitialValues({});
    cache = photoCache ?? FakePhotoCache(stored: List.of(stored));
    for (final p in plants) {
      await firestore
          .collection('users')
          .doc(uid)
          .collection('my_plants')
          .doc(p['uuid'] as String)
          .set(p);
    }
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final router = GoRouter(
      initialLocation: AppRoutes.collection,
      routes: [
        GoRoute(
          path: AppRoutes.collection,
          builder: (_, _) => withTab
              ? MyPlantsScreen(now: () => _morning)
              : const Scaffold(body: Text('tab page')),
        ),
        GoRoute(
          path: AppRoutes.myPlant,
          builder: (_, s) =>
              PlantScreen(uuid: s.pathParameters['uuid']!, now: () => _morning),
        ),
        GoRoute(
          path: AppRoutes.camera,
          builder: (_, s) => Text('camera page ${s.uri.query}'),
        ),
        GoRoute(
          path: AppRoutes.garden,
          builder: (_, _) => const Text('garden page'),
        ),
        GoRoute(
          path: '/scans/:id/full',
          builder: (_, s) => Text('full result ${s.pathParameters['id']}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserIdProvider.overrideWithValue(uid),
          firebaseFirestoreProvider.overrideWithValue(firestore),
          apiServiceProvider.overrideWithValue(api),
          myPlantsClockProvider.overrideWithValue(() => _morning),
          privatePhotoCacheManagerProvider.overrideWithValue(cache),
          undecidedScansProvider.overrideWith((ref) async => const []),
          ...overrides,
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
    router.push(myPlantPath(uuid));
    if (!settlePage) {
      // A spinner never settles: pump past the route transition instead.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      return;
    }
    await tester.pumpAndSettle();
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

  ProviderContainer get container => ProviderScope.containerOf(
    tester.element(find.byType(PlantScreen)),
    listen: false,
  );
}

Finder _stepperOf(String key) => find.byKey(ValueKey('stepper-$key'));

Finder _plus(String key) => find.descendant(
  of: _stepperOf(key),
  matching: find.byKey(IntervalStepper.increaseKey),
);

Finder _minus(String key) => find.descendant(
  of: _stepperOf(key),
  matching: find.byKey(IntervalStepper.decreaseKey),
);

void main() {
  testWidgets('renders every section from a full mirror doc', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    // 1–2: top bar, name, scientific name.
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.byTooltip('More'), findsOneWidget);
    expect(find.text('Monstera'), findsWidgets);
    expect(find.text('Monstera deliciosa'), findsOneWidget);
    // 3–4: health chip and summary.
    expect(find.text('Needs attention'), findsWidgets);
    expect(find.textContaining('· scan Dec 3'), findsOneWidget);
    expect(
      find.text('Last scan found leaf yellowing, likely from overwatering.'),
      findsOneWidget,
    );
    // 5: actions.
    expect(find.text('Log watering'), findsOneWidget);
    expect(find.text('Re-scan'), findsOneWidget);
    // 6: next care.
    expect(find.text('Next care'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('every 7 days · last Dec 11'), findsOneWidget);
    expect(find.text('In 12 days'), findsOneWidget);
    expect(find.text('every 30 days'), findsOneWidget);
    // 7: likes.
    expect(find.text('Likes'), findsOneWidget);
    expect(find.text('Suggested for this species'), findsOneWidget);
    expect(find.text('Bright indirect'), findsOneWidget);
    expect(find.text('18–27 °C'), findsOneWidget);
    expect(find.text('50–70 %'), findsOneWidget);
    // 8: history, pending first.
    expect(find.text('Health over time'), findsOneWidget);
    expect(find.text('Keep or dismiss'), findsOneWidget);
    expect(find.text('Dec 3 · scan'), findsOneWidget);
    expect(find.text('Nov 20 · you'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Keep or dismiss')).dx,
      lessThan(tester.getTopLeft(find.text('Dec 3 · scan')).dx),
    );
    // The scan's photo tries the cover roles in the server's order.
    final first = tester.widgetList<ApiImage>(find.byType(ApiImage)).first;
    expect(
      first.url,
      'http://test/api/v1/plant-identification/scans/$_rescan/photos/whole/',
    );
    // 9: schedule.
    expect(find.text('Schedule'), findsOneWidget);
    expect(find.text('Suggested 7 for this species'), findsOneWidget);
    expect(find.text('7 days'), findsOneWidget);
    expect(find.text('30 days'), findsOneWidget);
    expect(find.text('Reminders'), findsOneWidget);
    // 10–11: about and remove.
    expect(find.text('About'), findsOneWidget);
    expect(find.text('By the east window.'), findsOneWidget);
    expect(find.text('Remove plant'), findsOneWidget);

    // The pending tile opens the scan's full result.
    await tester.tap(find.text('Keep or dismiss'));
    await tester.pumpAndSettle();
    expect(find.text('full result $_rescan'), findsOneWidget);
  });

  testWidgets('hides Likes when conditions null', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera(withConditions: false)]);
    expect(find.text('Likes'), findsNothing);
    expect(find.text('Suggested for this species'), findsNothing);
    expect(find.text('Next care'), findsOneWidget);
  });

  testWidgets('health chip sets status via set_health', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.byKey(const ValueKey('health-chip')));
    await tester.pumpAndSettle();
    expect(find.byType(HealthSheet), findsOneWidget);
    await tester.tap(find.text('Thriving'));
    await tester.pumpAndSettle();
    await settle(tester);

    final doc = (await rig.actionDocs()).single;
    expect(doc['type'], 'set_health');
    expect(doc['payload'], {'plant': monsteraId, 'status': 'thriving'});
    expect(find.textContaining('· set by you'), findsOneWidget);
  });

  testWidgets('the health chip is one semantics node with a tap', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    final node = tester.getSemantics(find.byKey(const ValueKey('health-chip')));
    expect(node.childrenCount, 0);
    expect(node.label, startsWith('Health: Needs attention'));
    tester.semantics.tap(find.semantics.byLabel(RegExp(r'^Health: ')));
    await tester.pumpAndSettle();
    expect(find.byType(HealthSheet), findsOneWidget);
    handle.dispose();
  });

  testWidgets('five quick stepper taps send one set_schedule with the final '
      'value', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    for (var i = 0; i < 5; i++) {
      await tester.tap(_plus('water'));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('12 days'), findsOneWidget);
    expect(await rig.actionDocs(), isEmpty, reason: 'still debouncing');

    await tester.pump(const Duration(milliseconds: 600));
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['type'], 'set_schedule');
    expect(doc['payload'], {'plant': monsteraId, 'watering_days': 12});
    expect(find.text('12 days'), findsOneWidget, reason: 'overlay keeps it');
  });

  testWidgets('a stepper change is sent when the screen closes within the '
      'debounce', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(_minus('water'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await settle(tester);
    expect(find.text('tab page'), findsOneWidget);
    final doc = (await rig.actionDocs()).single;
    expect(doc['payload'], {'plant': monsteraId, 'watering_days': 6});
  });

  testWidgets('stepper clamps at 60 and 1', (tester) async {
    var value = 59;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light, AppDensity.cozy),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => IntervalStepper(
              value: value,
              min: 1,
              max: 60,
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(IntervalStepper.increaseKey));
    await tester.pump();
    await tester.tap(find.byKey(IntervalStepper.increaseKey));
    await tester.pump();
    expect(value, 60);
    expect(find.text('60 days'), findsOneWidget);

    value = 2;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light, AppDensity.cozy),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => IntervalStepper(
              value: value,
              min: 1,
              max: 60,
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(IntervalStepper.decreaseKey));
    await tester.pump();
    await tester.tap(find.byKey(IntervalStepper.decreaseKey));
    await tester.pump();
    expect(value, 1);
    expect(find.text('1 day'), findsOneWidget);
  });

  testWidgets('fertilize 0 shows Off', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera(fertilizingDays: 7)]);

    // 7 is the lowest interval: one step down stops feeding.
    await tester.tap(_minus('fertilize'));
    await tester.pump();
    expect(
      find.descendant(of: _stepperOf('fertilize'), matching: find.text('Off')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 600));
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['payload'], {'plant': monsteraId, 'fertilizing_days': 0});
    expect(
      find.descendant(of: _stepperOf('fertilize'), matching: find.text('Off')),
      findsOneWidget,
    );
    // And one step up from Off starts again at 7.
    await tester.tap(_plus('fertilize'));
    await tester.pump();
    expect(
      find.descendant(
        of: _stepperOf('fertilize'),
        matching: find.text('7 days'),
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('an unset watering interval reads Not set; + saves the '
      'suggestion', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera(wateringDays: null)]);
    await tester.ensureVisible(_stepperOf('water'));
    expect(
      find.descendant(of: _stepperOf('water'), matching: find.text('Not set')),
      findsOneWidget,
    );

    // The first tap sets the species' suggested 7, not 8.
    await tester.tap(_plus('water'));
    await tester.pump();
    expect(
      find.descendant(of: _stepperOf('water'), matching: find.text('7 days')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 600));
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['payload'], {'plant': monsteraId, 'watering_days': 7});
  });

  testWidgets('edit name over 200 chars is refused in the sheet', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.byKey(const ValueKey('about-name')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'x' * 201);
    await tester.pump();
    expect(find.text('Use 200 characters or fewer.'), findsOneWidget);
    final save = find.widgetWithText(FilledButton, 'Save');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);

    // A valid name is saved.
    await tester.enterText(find.byType(TextField), 'Big Monstera');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpAndSettle();
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['type'], 'edit');
    expect(doc['payload'], {
      'plant': monsteraId,
      'common_name': 'Big Monstera',
    });
    expect(find.text('Big Monstera'), findsWidgets);
  });

  testWidgets('a blank name is refused too', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.byKey(const ValueKey('about-name')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    final save = find.widgetWithText(FilledButton, 'Save');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
  });

  testWidgets('remove confirms, sends remove, pops', (tester) async {
    String key(String id, String role) =>
        'user-1|http://test/api/v1/plant-identification/scans/$id/photos/$role/';
    // The hero is an older kept scan's photo, in neither list.
    const heroScan = '4e5f6a7b-8c9d-4e0f-8a1b-2c3d4e5f6a7b';
    final doc = _monstera()
      ..['photo_url'] =
          'http://test/api/v1/plant-identification/scans/$heroScan/photos/leaf/';
    final rig = _Rig(tester);
    await rig.pump(
      plants: [doc],
      stored: [
        key(_scanA, 'whole'),
        key(_rescan, 'leaf'),
        key(heroScan, 'leaf'),
        key('ffffffff-ffff-4fff-8fff-ffffffffffff', 'whole'),
      ],
    );

    await tester.ensureVisible(find.text('Remove plant'));
    await tester.tap(find.text('Remove plant'));
    await tester.pumpAndSettle();
    expect(find.textContaining('photos and scans'), findsOneWidget);

    // Cancel sends nothing.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await rig.actionDocs(), isEmpty);

    await tester.tap(find.text('Remove plant'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pump();
    expect(
      find.text("This plant isn't in My Plants any more"),
      findsNothing,
      reason: 'no not-found flash while it leaves',
    );
    await tester.pumpAndSettle();
    await settle(tester);

    expect(find.text('tab page'), findsOneWidget);
    expect(find.byType(PlantScreen), findsNothing);
    final action = (await rig.actionDocs()).single;
    expect(action['type'], 'remove');
    expect(action['payload'], {'plant': monsteraId});
    // Every photo of the plant's scans on disk, and those shown this
    // session; never another scan's.
    expect(
      rig.cache.removed,
      containsAll([
        key(_scanA, 'whole'),
        key(_rescan, 'leaf'),
        key(heroScan, 'leaf'),
      ]),
    );
    expect(rig.cache.removed.where((k) => k.contains('ffffffff')), isEmpty);
  });

  testWidgets('Remove plant is also in the ··· menu', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove plant').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('photos and scans'), findsOneWidget);
  });

  testWidgets('plant menu opens other care tasks', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Other care tasks'), findsWidgets);
    await tester.tap(find.text('Other care tasks'));
    await tester.pumpAndSettle();
    expect(find.text('garden page'), findsOneWidget);
  });

  testWidgets('a plant missing from a cache-only snapshot keeps loading', (
    tester,
  ) async {
    // Offline after a fresh install, or the cache predates the plant: only
    // the server can say it is gone.
    final rig = _Rig(tester);
    await rig.pump(
      overrides: [
        myPlantsViewProvider.overrideWithValue(
          const MyPlantsView(loaded: true, isFromCache: true),
        ),
      ],
      settlePage: false,
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text("This plant isn't in My Plants any more"), findsNothing);
  });

  testWidgets('a plant missing from a server snapshot is not found', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(
      overrides: [
        myPlantsViewProvider.overrideWithValue(
          const MyPlantsView(loaded: true),
        ),
      ],
    );
    expect(find.text("This plant isn't in My Plants any more"), findsOneWidget);
  });

  testWidgets('unknown uuid shows the not-found state', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: [_monstera()],
      uuid: '00000000-0000-4000-8000-000000000000',
    );
    expect(find.text("This plant isn't in My Plants any more"), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Back'));
    await tester.pumpAndSettle();
    expect(find.text('tab page'), findsOneWidget);
  });

  testWidgets('Log watering sends log_care after the undo window', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.text('Log watering'));
    await settle(tester);
    expect(find.text('Watered Monstera'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect(await rig.actionDocs(), isEmpty);
    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['type'], 'log_care');
    expect(doc['payload'], {'plant': monsteraId, 'activity': 'watering'});
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('Re-scan opens the camera for this plant', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.text('Re-scan'));
    await tester.pumpAndSettle();
    expect(
      find.text('camera page mode=diagnose&plant=$monsteraId'),
      findsOneWidget,
    );
  });

  testWidgets('a rejection shows once with the tab mounted under it', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()], withTab: true);

    await rig.firestore
        .collection('users')
        .doc(uid)
        .collection('my_plants_actions')
        .doc('a1')
        .set({
          'type': 'set_health',
          'payload': {'plant': monsteraId, 'status': 'healthy'},
          'client_ts': DateTime.utc(2026, 12, 18),
          'status': 'rejected',
          'reason': 'invalid_payload',
        });
    await settle(tester);
    expect(find.text("That change couldn't be saved."), findsOneWidget);
    // Take it down: a second copy queued behind it would show next.
    ScaffoldMessenger.of(
      tester.element(find.byType(PlantScreen)),
    ).hideCurrentSnackBar();
    await tester.pumpAndSettle();
    expect(
      find.text("That change couldn't be saved."),
      findsNothing,
      reason: 'no second copy queued behind the first',
    );
    expect(rig.container.read(myPlantsPendingProvider).rejections, isEmpty);
  });

  testWidgets('tap targets are at least 44 pt, and the chip margin taps too', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    for (final f in [
      find.byKey(HealthChip.tapTargetKey),
      find.byTooltip('Back'),
      find.byTooltip('More'),
      _plus('water'),
      _minus('water'),
      _plus('fertilize'),
    ]) {
      final size = tester.getSize(f);
      expect(size.height, greaterThanOrEqualTo(44), reason: '$f');
      expect(size.width, greaterThanOrEqualTo(44), reason: '$f');
    }
    // Just above the drawn chip, inside its 44 pt row.
    final target = tester.getRect(find.byKey(HealthChip.tapTargetKey));
    await tester.tapAt(target.topLeft + const Offset(6, 2));
    await tester.pumpAndSettle();
    expect(find.byType(HealthSheet), findsOneWidget);
  });

  testWidgets('a scan photo falls back through the cover roles to an icon', (
    tester,
  ) async {
    // Earlier tests left these URLs loading forever in the image cache.
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    final rig = _Rig(tester);
    await rig.pump(
      plants: [_monstera(pendingRescans: const [])],
      photoCache: _FailingCache(),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final urls = [
      for (final w in tester.widgetList<ApiImage>(find.byType(ApiImage))) w.url,
    ];
    String url(String role) =>
        'http://test/api/v1/plant-identification/scans/$_scanA/photos/$role/';
    expect(urls, [url('whole'), url('leaf'), url('problem'), url('flower')]);
    expect(
      find.descendant(
        of: find.byType(ScanCoverPhoto),
        matching: find.byIcon(LucideIcons.scanLine),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the Reminders switch sends set_schedule at once', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['type'], 'set_schedule');
    expect(doc['payload'], {'plant': monsteraId, 'reminders_enabled': false});
  });

  testWidgets('a stepper change is sent when the app goes to the background', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(_plus('water'));
    await tester.pump(const Duration(milliseconds: 100));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['payload'], {'plant': monsteraId, 'watering_days': 8});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the steppers stop at 60 and 180 on the screen', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera(wateringDays: 58, fertilizingDays: 178)]);

    for (var i = 0; i < 3; i++) {
      await tester.tap(_plus('water'));
      await tester.tap(_plus('fertilize'));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      find.descendant(of: _stepperOf('water'), matching: find.text('60 days')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _stepperOf('fertilize'),
        matching: find.text('180 days'),
      ),
      findsOneWidget,
    );
    for (final key in ['water', 'fertilize']) {
      final plus = find.descendant(
        of: _plus(key),
        matching: find.byType(IconButton),
      );
      expect(tester.widget<IconButton>(plus).onPressed, isNull, reason: key);
    }
    await tester.pump(const Duration(milliseconds: 600));
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['payload'], {
      'plant': monsteraId,
      'watering_days': 60,
      'fertilizing_days': 180,
    });
  });

  testWidgets('Log watering then Undo writes nothing', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.text('Log watering'));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400)); // snackbar in
    await tester.tap(find.text('Undo'));
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(await rig.actionDocs(), isEmpty);
    expect(find.text('every 7 days · last Dec 11'), findsOneWidget);
  });

  testWidgets('Undo after the app went inactive says it is already saved', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_monstera()]);

    await tester.tap(find.text('Log watering'));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400)); // snackbar in
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750));

    expect(find.text('Already saved'), findsOneWidget);
    expect((await rig.actionDocs()).single['type'], 'log_care');
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
  });

  testWidgets('text scale 2.0 no overflow', (tester) async {
    final rig = _Rig(tester);
    final doc = _monstera();
    doc['common_name'] = "Epipremnum aureum 'Marble Queen' the big one";
    doc['scientific_name'] = "Dracaena trifasciata 'Laurentii' (Sansevieria)";
    await rig.pump(plants: [doc], size: const Size(375, 9000), textScale: 2);
    expect(tester.takeException(), isNull);
    expect(find.text('Remove plant'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('health-chip')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'health sheet');
    Navigator.of(tester.element(find.byType(HealthSheet))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('about-notes')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'notes sheet');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Remove plant'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'remove dialog');
  });
}
