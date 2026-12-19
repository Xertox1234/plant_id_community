import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart'
    show AppDensity, CanopyThemeAccess;
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart'
    show SeenRejectionsStore;
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/my_plants_screen.dart';
import 'package:plant_community_mobile/features/my_plants/plant_screen.dart';
import 'package:plant_community_mobile/features/my_plants/providers.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/plant_grid_card.dart';
import 'package:plant_community_mobile/features/scan/scan_decisions.dart';
import 'package:plant_community_mobile/features/scan/scan_job_tracker.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';

import '../scan/fake_scan_job_tracker.dart';

const _uid = 'u1';
const _monstera = '1a2b3c4d-0000-4e5f-8a9b-0c1d2e3f4a51';
const _snake = '1a2b3c4d-0000-4e5f-8a9b-0c1d2e3f4a54';
const _pothos = '1a2b3c4d-0000-4e5f-8a9b-0c1d2e3f4a53';
const _gone = '1a2b3c4d-0000-4e5f-8a9b-0c1d2e3f4a99';
const _unscheduled = '1a2b3c4d-0000-4e5f-8a9b-0c1d2e3f4a55';

/// Noon local time on the day every test runs on.
final _now = DateTime(2026, 12, 18, 12);

String _at(int dayOffset) =>
    DateTime(2026, 12, 18 + dayOffset, 9).toUtc().toIso8601String();

/// Made-up plants shaped like the mockup's frame 2. No photo URLs: a photo
/// would reach the network cache in a widget test.
Map<String, Map<String, dynamic>> _mirror() => {
  _monstera: {
    'uuid': _monstera,
    'common_name': 'Monstera',
    'scientific_name': 'Monstera deliciosa',
    'health': {
      'status': 'fair',
      'label': 'Needs attention',
      'source': 'scan',
      'summary': 'Last scan found leaf yellowing, likely from overwatering.',
      'updated_at': '2026-12-03T15:00:00Z',
    },
    'next_tasks': [
      {'task_type': 'watering', 'scheduled_date': _at(0)},
      {'task_type': 'fertilizing', 'scheduled_date': _at(12)},
    ],
    'care': {
      'watering_days': 7,
      'fertilizing_days': 30,
      'reminders_enabled': true,
      'suggested': {'watering_days': 7, 'fertilizing_days': 30},
    },
    'conditions': {
      'light': 'Bright, indirect',
      'temp_min_c': 18,
      'temp_max_c': 27,
      'humidity_min': 60,
      'humidity_max': 80,
    },
    'recent_care': [
      {
        'uuid': 'c1',
        'activity_type': 'watering',
        'notes': '',
        'log_date': '2026-12-11T15:00:00Z',
      },
    ],
    'health_history': [
      {
        'scan_uuid': null,
        'finished_at': '2026-11-20T15:00:00Z',
        'status': 'healthy',
        'summary': '',
        'source': 'manual',
      },
      {
        'scan_uuid': 'scan-old',
        'finished_at': '2026-12-03T15:00:00Z',
        'status': 'fair',
        'summary': 'Leaf yellowing',
        'source': 'scan',
      },
    ],
    'pending_rescans': [
      {'scan_uuid': 'scan-new', 'created_at': '2026-12-18T10:00:00Z'},
    ],
    'added_at': '2026-12-01T00:00:00Z',
  },
  _snake: {
    'uuid': _snake,
    'common_name': 'Snake plant',
    'scientific_name': 'Dracaena trifasciata ‘Laurentii’ (Sansevieria)',
    // No label and no conditions: nothing may be invented for either.
    'health': {'status': 'healthy', 'label': ''},
    'next_tasks': [
      {'task_type': 'watering', 'scheduled_date': _at(12)},
    ],
    'care': {'watering_days': 14},
    'added_at': '2026-12-01T00:00:00Z',
  },
  _pothos: {
    'uuid': _pothos,
    'common_name': 'Epipremnum aureum ‘Marble Queen’',
    'scientific_name': 'Epipremnum aureum',
    'health': {'status': 'healthy', 'label': 'Healthy'},
    'next_tasks': [
      {'task_type': 'watering', 'scheduled_date': _at(3)},
      {'task_type': 'fertilizing', 'scheduled_date': _at(1)},
    ],
    'care': {'watering_days': 5, 'fertilizing_days': 1},
    'added_at': '2026-12-01T00:00:00Z',
  },
  // No watering schedule: a logged watering has no task to mark.
  _unscheduled: {
    'uuid': _unscheduled,
    'common_name': 'Desk fern',
    'scientific_name': '',
    'health': {'status': 'healthy', 'label': 'Healthy'},
    'next_tasks': <Map<String, dynamic>>[],
    'care': <String, dynamic>{},
    'added_at': '2026-11-01T00:00:00Z',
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

/// Records dismisses and removals without the API or the photo cache; a
/// removal still goes through the outbox, as the real one does.
class _FakeDecisions extends ScanDecisions {
  _FakeDecisions(super.ref, this._r, this.calls);

  final Ref _r;
  final List<String> calls;

  @override
  Future<void> dismiss(String jobId) async => calls.add('dismiss:$jobId');

  @override
  Future<void> removePlant(MyPlant plant) async {
    calls.add('remove:${plant.uuid}');
    await _r.read(myPlantsOutboxProvider).remove(plant.uuid);
  }
}

class _Rig {
  _Rig(this.db, this.router);

  final FakeFirebaseFirestore db;
  final GoRouter router;
  final decisions = <String>[];

  CollectionReference<Map<String, dynamic>> get actions =>
      db.collection('users').doc(_uid).collection('my_plants_actions');

  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> docs() async =>
      (await actions.get()).docs;

  String get location => router.routeInformationProvider.value.uri.toString();
}

Future<_Rig> _pump(
  WidgetTester tester, {
  String location = '/my-plants/$_monstera',
  double textScale = 1,
  bool reduceMotion = false,
  Brightness brightness = Brightness.light,
  Size size = const Size(375, 812),
  String? uid = _uid,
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
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: AppRoutes.myPlants,
        builder: (_, _) => MyPlantsScreen(now: () => _now),
        routes: [
          GoRoute(
            path: ':uuid',
            redirect: plantRouteRedirect,
            pageBuilder: plantPage,
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.camera,
        builder: (_, state) => Text('camera ${state.uri}'),
      ),
    ],
  );
  addTearDown(router.dispose);
  final rig = _Rig(db, router);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentUserIdProvider.overrideWithValue(uid),
        firebaseFirestoreProvider.overrideWithValue(db),
        apiServiceProvider.overrideWithValue(_FakeApi()),
        myPlantsClockProvider.overrideWithValue(() => _now),
        seenRejectionsStoreProvider.overrideWithValue(_MemoryStore()),
        undecidedScansProvider.overrideWith((ref) async => const []),
        scanJobTrackerProvider.overrideWith(
          () => FakeScanJobTracker(const ScanTrackerState()),
        ),
        scanDecisionsProvider.overrideWith(
          (ref) => _FakeDecisions(ref, ref, rig.decisions),
        ),
      ],
      child: MaterialApp.router(
        theme: AppTheme.build(brightness, AppDensity.cozy),
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
          ),
          child: child!,
        ),
      ),
    ),
  );
  await _settle(tester);
  return rig;
}

/// Lets the fake Firestore streams deliver and the page transition end.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 400));
  for (var i = 0; i < 3; i++) {
    await tester.pump();
  }
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    200,
    scrollable: find
        .descendant(
          of: find.byType(PlantScreen),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pump();
}

/// Scrolls the page to its end.
Future<void> _scrollToEnd(WidgetTester tester) =>
    _scrollTo(tester, find.byKey(PlantScreen.removeButtonKey));

void main() {
  testWidgets('renders_all_sections_from_mirror', (tester) async {
    await _pump(tester);

    expect(find.byKey(PlantScreen.menuKey), findsOneWidget);
    expect(find.text('Monstera'), findsWidgets);
    expect(find.text('Monstera deliciosa'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(PlantScreen.healthChipKey),
        matching: find.text('Needs attention'),
      ),
      findsOneWidget,
    );
    expect(find.text('· scan Dec 3'), findsOneWidget);
    expect(
      find.text('Last scan found leaf yellowing, likely from overwatering.'),
      findsOneWidget,
    );
    expect(find.text('Log watering'), findsOneWidget);
    expect(find.text('Re-scan'), findsOneWidget);

    await _scrollTo(tester, find.text('Next care'));
    expect(find.text('Today'), findsWidgets);
    expect(find.text('every 7 days · last Dec 11'), findsOneWidget);
    expect(find.text('In 12 days'), findsOneWidget);
    expect(find.text('every 30 days'), findsOneWidget);

    await _scrollTo(tester, find.text('Bright, indirect'));
    expect(find.text('Likes'), findsOneWidget);
    expect(find.text('18–27 °C'), findsOneWidget);
    expect(find.text('60–80 %'), findsOneWidget);

    await _scrollTo(tester, find.text('Health over time'));
    await _scrollTo(tester, find.text('Nov 20 · you'));
    expect(find.text('Dec 3 · scan'), findsOneWidget);
    expect(find.text('Keep or dismiss'), findsOneWidget);
    // Newest first: the pending re-scan, then Dec 3, then Nov 20.
    final xPending = tester.getTopLeft(find.text('Keep or dismiss')).dx;
    final xDec = tester.getTopLeft(find.text('Dec 3 · scan')).dx;
    final xNov = tester.getTopLeft(find.text('Nov 20 · you')).dx;
    expect(xPending < xDec && xDec < xNov, isTrue);

    await _scrollTo(tester, find.text('Reminders'));
    expect(find.text('Schedule'), findsOneWidget);
    expect(find.text('Water every'), findsOneWidget);
    expect(find.text('Suggested 7 for this species'), findsOneWidget);
    expect(find.text('7 days'), findsOneWidget);
    expect(find.text('Suggested 30 for this species'), findsOneWidget);
    expect(find.text('30 days'), findsOneWidget);

    await _scrollToEnd(tester);
    expect(find.text('About'), findsOneWidget);
    expect(find.text('Name'), findsOneWidget);
    expect(find.text('Notes'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('conditions_hidden_when_null', (tester) async {
    await _pump(tester, location: '/my-plants/$_snake');
    await _scrollToEnd(tester);
    expect(find.text('Likes'), findsNothing);
    expect(find.text('Schedule'), findsOneWidget);
  });

  testWidgets('empty health label shows Set health, never an invented one', (
    tester,
  ) async {
    await _pump(tester, location: '/my-plants/$_snake');
    expect(
      find.descendant(
        of: find.byKey(PlantScreen.healthChipKey),
        matching: find.text('Set health'),
      ),
      findsOneWidget,
    );
    expect(find.text('Healthy'), findsNothing);
  });

  testWidgets('health_pick_sends_set_health_fair_for_needs_attention', (
    tester,
  ) async {
    final rig = await _pump(tester, location: '/my-plants/$_snake');

    await tester.tap(find.byKey(PlantScreen.healthChipKey));
    await tester.pumpAndSettle();
    for (final l in ['Thriving', 'Healthy', 'Needs attention', 'Struggling']) {
      expect(find.text(l), findsOneWidget);
    }
    await tester.tap(find.text('Needs attention'));
    await _settle(tester);

    final docs = await rig.docs();
    expect(docs, hasLength(1));
    expect(docs.single['type'], 'set_health');
    expect(docs.single['payload'], {'plant': _snake, 'status': 'fair'});
    // The overlay shows the pick at once.
    expect(
      find.descendant(
        of: find.byKey(PlantScreen.healthChipKey),
        matching: find.text('Needs attention'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('stepper_debounces_to_one_set_schedule', (tester) async {
    final rig = await _pump(tester);
    await _scrollTo(tester, find.text('Reminders'));

    final plus = find.byKey(const ValueKey('water-plus'));
    for (var i = 0; i < 3; i++) {
      await tester.tap(plus);
      await tester.pump(const Duration(milliseconds: 300));
    }
    // Shown at once, sent only once the taps stop.
    expect(find.text('10 days'), findsOneWidget);
    expect(await rig.docs(), isEmpty);

    await tester.pump(const Duration(milliseconds: 600));
    await _settle(tester);
    final docs = await rig.docs();
    expect(docs, hasLength(1));
    expect(docs.single['type'], 'set_schedule');
    expect(docs.single['payload'], {'plant': _monstera, 'watering_days': 10});
  });

  testWidgets('stepping back to the mirror value sends nothing', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _scrollTo(tester, find.text('Reminders'));

    await tester.tap(find.byKey(const ValueKey('water-plus')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byKey(const ValueKey('water-minus')));
    await tester.pump(const Duration(milliseconds: 700));
    await _settle(tester);
    expect(await rig.docs(), isEmpty);
  });

  testWidgets('a step then Back within the debounce is still sent', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _scrollTo(tester, find.text('Reminders'));

    await tester.tap(find.byKey(const ValueKey('water-plus')));
    await tester.pump(const Duration(milliseconds: 100));
    rig.router.go(AppRoutes.myPlants);
    await _settle(tester);

    final docs = await rig.docs();
    expect(docs, hasLength(1));
    expect(docs.single['payload'], {'plant': _monstera, 'watering_days': 8});
  });

  testWidgets('fertilize_zero_shows_off', (tester) async {
    final rig = await _pump(tester, location: '/my-plants/$_pothos');
    await _scrollTo(tester, find.text('Reminders'));

    expect(find.text('1 day'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('fertilize-minus')));
    await tester.pump();
    expect(find.text('Off'), findsWidgets);

    await tester.pump(const Duration(milliseconds: 700));
    await _settle(tester);
    final docs = await rig.docs();
    expect(docs, hasLength(1));
    expect(docs.single['payload'], {'plant': _pothos, 'fertilizing_days': 0});
  });

  testWidgets('remove_requires_confirm_then_sends_remove_and_pops', (
    tester,
  ) async {
    final rig = await _pump(tester);

    await tester.tap(find.byKey(PlantScreen.menuKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove plant').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('scan photos'), findsOneWidget);
    expect(find.textContaining('cannot be undone'), findsOneWidget);

    // Cancel changes nothing.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await rig.docs(), isEmpty);
    expect(rig.decisions, isEmpty);

    await tester.tap(find.byKey(PlantScreen.menuKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove plant').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pump();
    // Never a "removed" flash on the way out.
    expect(find.text('This plant was removed'), findsNothing);
    await _settle(tester);

    expect(rig.decisions, ['remove:$_monstera']);
    final docs = await rig.docs();
    expect(docs.single['type'], 'remove');
    expect(rig.location, AppRoutes.myPlants);
    expect(find.text('This plant was removed'), findsNothing);
  });

  testWidgets('pending_rescan_tile_keep_sends_keep_scan', (tester) async {
    final rig = await _pump(tester);
    await _scrollTo(tester, find.text('Keep or dismiss'));

    await tester.tap(find.byKey(const ValueKey('rescan-keep-scan-new')));
    await _settle(tester);

    final docs = await rig.docs();
    expect(docs, hasLength(1));
    expect(docs.single['type'], 'keep_scan');
    expect(docs.single['payload'], {'scan': 'scan-new'});
    // Kept: the tile leaves, so a second tap cannot queue a second keep.
    expect(find.text('Keep or dismiss'), findsNothing);
  });

  testWidgets('pending re-scan Dismiss dismisses through the API', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _scrollTo(tester, find.text('Keep or dismiss'));

    await tester.tap(find.byKey(const ValueKey('rescan-dismiss-scan-new')));
    await _settle(tester);

    expect(rig.decisions, ['dismiss:scan-new']);
    expect(await rig.docs(), isEmpty);
    expect(find.text('Keep or dismiss'), findsNothing);
  });

  testWidgets('missing_plant_shows_removed_message', (tester) async {
    final rig = await _pump(tester, location: '/my-plants/$_gone');

    expect(find.text('This plant was removed'), findsOneWidget);
    await tester.tap(find.text('Back to My Plants'));
    await _settle(tester);
    expect(rig.location, AppRoutes.myPlants);
  });

  testWidgets('signed out: the sign-in prompt, never "removed"', (
    tester,
  ) async {
    // An old care push or a leftover reminder tapped after sign-out.
    await _pump(tester, uid: null);

    expect(find.text('Sign in to see your plants'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('This plant was removed'), findsNothing);
  });

  testWidgets('the health chip is a 44 pt target', (tester) async {
    await _pump(tester);
    final chip = tester.getSize(find.byKey(PlantScreen.healthChipKey));
    expect(chip.width, greaterThanOrEqualTo(44));
    expect(chip.height, greaterThanOrEqualTo(44));
  });

  for (final brightness in Brightness.values) {
    testWidgets('shadows come from the theme tokens (${brightness.name})', (
      tester,
    ) async {
      await _pump(tester, brightness: brightness);
      final ext = tester.element(find.byType(PlantScreen)).canopy;
      final tokens = {...ext.shadow1, ...ext.shadow2, ...ext.shadow3};
      final used = [
        for (final box in tester.widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(PlantScreen),
            matching: find.byType(DecoratedBox),
          ),
        ))
          if (box.decoration case BoxDecoration(:final boxShadow?))
            ...boxShadow,
      ];
      expect(used, isNotEmpty);
      for (final s in used) {
        expect(tokens, contains(s), reason: '$s is not a theme shadow');
      }
    });
  }

  testWidgets('a value that is not a uuid goes back to the list', (
    tester,
  ) async {
    final rig = await _pump(tester, location: '/my-plants/not-a-plant');
    expect(rig.location, AppRoutes.myPlants);
    expect(find.byType(PlantScreen), findsNothing);
  });

  testWidgets('reduced_motion_disables_hero', (tester) async {
    await _pump(tester, reduceMotion: true);

    final hero = find.byWidgetPredicate(
      (w) => w is Hero && w.tag == 'plant-photo-$_monstera',
    );
    expect(hero, findsOneWidget);
    final mode = tester.widget<HeroMode>(
      find.ancestor(of: hero, matching: find.byType(HeroMode)).first,
    );
    expect(mode.enabled, isFalse);
    final route = ModalRoute.of(tester.element(find.byType(PlantScreen)))!;
    expect(route.transitionDuration, const Duration(milliseconds: 150));
  });

  testWidgets('full motion keeps the Heroes and a 300 ms fade', (tester) async {
    await _pump(tester);
    final hero = find.byWidgetPredicate(
      (w) => w is Hero && w.tag == 'plant-head-$_monstera',
    );
    expect(hero, findsOneWidget);
    final modes = tester.widgetList<HeroMode>(
      find.ancestor(of: hero, matching: find.byType(HeroMode)),
    );
    expect(modes.every((m) => m.enabled), isTrue);
    final route = ModalRoute.of(tester.element(find.byType(PlantScreen)))!;
    expect(route.transitionDuration, const Duration(milliseconds: 300));
  });

  testWidgets('tapping a grid card morphs into the plant page', (tester) async {
    final rig = await _pump(
      tester,
      location: AppRoutes.myPlants,
      size: const Size(375, 2000),
    );
    // The name, not the centre: the centre of a photo-less card is its
    // "Add photo" pill.
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('plant-$_monstera')),
        matching: find.text('Monstera'),
      ),
    );
    // Mid-flight frames: the shuttle flies, and never overflows.
    var flew = false;
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.takeException(), isNull);
      flew |= find.byKey(PlantScreen.headShuttleKey).evaluate().isNotEmpty;
    }
    expect(flew, isTrue);
    await _settle(tester);
    expect(rig.location, '/my-plants/$_monstera');
    expect(find.byType(PlantScreen), findsOneWidget);
    expect(find.byType(PlantGridCard), findsNothing);

    // And back again, flying home.
    await tester.tap(find.byKey(PlantScreen.backKey));
    flew = false;
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.takeException(), isNull);
      flew |= find.byKey(PlantScreen.headShuttleKey).evaluate().isNotEmpty;
    }
    expect(flew, isTrue);
    await _settle(tester);
    expect(rig.location, AppRoutes.myPlants);
  });

  testWidgets('swipe down at the top pops the page', (tester) async {
    final rig = await _pump(tester, location: AppRoutes.myPlants);
    rig.router.go('/my-plants/$_monstera');
    await _settle(tester);

    // A short drag does nothing.
    await tester.timedDrag(
      find.byType(PlantScreen),
      const Offset(0, 60),
      const Duration(milliseconds: 300),
    );
    await _settle(tester);
    expect(rig.location, '/my-plants/$_monstera');

    await tester.timedDrag(
      find.byType(PlantScreen),
      const Offset(0, 200),
      const Duration(milliseconds: 300),
    );
    await _settle(tester);
    expect(rig.location, AppRoutes.myPlants);
  });

  testWidgets('a swipe down while scrolled does not pop', (tester) async {
    final rig = await _pump(tester, location: AppRoutes.myPlants);
    rig.router.go('/my-plants/$_monstera');
    await _settle(tester);
    await _scrollTo(tester, find.text('Reminders'));

    await tester.timedDrag(
      find.byType(PlantScreen),
      const Offset(0, 160),
      const Duration(milliseconds: 300),
    );
    await _settle(tester);
    expect(rig.location, '/my-plants/$_monstera');
  });

  testWidgets('Log watering writes log_care and shows the pending state', (
    tester,
  ) async {
    final rig = await _pump(tester);

    await tester.tap(find.text('Log watering'));
    await _settle(tester);

    final docs = await rig.docs();
    expect(docs, hasLength(1));
    expect(docs.single['type'], 'log_care');
    expect(docs.single['payload'], {
      'plant': _monstera,
      'activity': 'watering',
    });
    // One done mark: the check icon, not a "✓" in the label as well.
    expect(find.text('Watered'), findsOneWidget);
    expect(find.textContaining('✓'), findsNothing);
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('Watered'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
        matching: find.byIcon(LucideIcons.check),
      ),
      findsOneWidget,
    );
    await _scrollTo(tester, find.text('Next care'));
    expect(find.text('Done, updating'), findsOneWidget);

    // A second tap while it waits sends nothing.
    await tester.tap(find.text('Watered'), warnIfMissed: false);
    await _settle(tester);
    expect(await rig.docs(), hasLength(1));
  });

  testWidgets('Log watering on a plant with no watering schedule still '
      'shows Watered', (tester) async {
    final rig = await _pump(tester, location: '/my-plants/$_unscheduled');

    await tester.tap(find.text('Log watering'));
    await _settle(tester);

    expect(await rig.docs(), hasLength(1));
    expect(find.text('Watered'), findsOneWidget);
    await tester.tap(find.text('Watered'), warnIfMissed: false);
    await _settle(tester);
    expect(await rig.docs(), hasLength(1), reason: 'no second log');
  });

  group('top bar over scrolled content', () {
    /// Scrolls the page so "Log watering" sits right under the Back button.
    Future<void> scrollWateringUnderBar(WidgetTester tester) async {
      final scrollable = find
          .descendant(
            of: find.byType(PlantScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      final position = tester.state<ScrollableState>(scrollable).position;
      final dy =
          tester.getCenter(find.text('Log watering')).dy -
          tester.getCenter(find.byKey(PlantScreen.backKey)).dy;
      position.jumpTo(position.pixels + dy);
      await tester.pump();
    }

    double backingOpacity(WidgetTester tester) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byKey(PlantScreen.topBarBackingKey),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;

    testWidgets('Back wins over the content scrolled under it', (tester) async {
      final rig = await _pump(tester, location: AppRoutes.myPlants);
      rig.router.go('/my-plants/$_monstera');
      await _settle(tester);
      await scrollWateringUnderBar(tester);

      // Between the two buttons: the bar absorbs the tap.
      final bar = tester.getCenter(find.byKey(PlantScreen.backKey));
      await tester.tapAt(Offset(187, bar.dy + 20));
      await _settle(tester);
      expect(await rig.docs(), isEmpty);
      expect(rig.location, '/my-plants/$_monstera');

      await tester.tapAt(bar);
      await _settle(tester);
      expect(await rig.docs(), isEmpty, reason: 'no log_care written');
      expect(rig.location, AppRoutes.myPlants);
    });

    testWidgets('the backing shows only once the page is scrolled', (
      tester,
    ) async {
      await _pump(tester);
      expect(backingOpacity(tester), 0);
      await scrollWateringUnderBar(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(backingOpacity(tester), 1);
      final box = tester.widget<DecoratedBox>(
        find.byKey(PlantScreen.topBarBackingKey),
      );
      final ground = tester.element(find.byType(PlantScreen)).canopy.ground;
      expect((box.decoration as BoxDecoration).color, ground);
    });

    testWidgets('reduced motion: the backing switches with no fade', (
      tester,
    ) async {
      await _pump(tester, reduceMotion: true);
      await scrollWateringUnderBar(tester);
      final fade = tester.widget<AnimatedOpacity>(
        find.ancestor(
          of: find.byKey(PlantScreen.topBarBackingKey),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(fade.duration, Duration.zero);
      expect(fade.opacity, 1);
    });
  });

  testWidgets('Re-scan opens the camera for this plant', (tester) async {
    await _pump(tester);
    await tester.tap(find.text('Re-scan'));
    await _settle(tester);
    expect(find.text('camera /camera?plant=$_monstera'), findsOneWidget);
  });

  testWidgets('About saves a trimmed name on blur, and never an empty one', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await _scrollToEnd(tester);

    final name = find.byKey(const ValueKey('about-name'));
    await tester.tap(name);
    await tester.enterText(name, '   ');
    FocusManager.instance.primaryFocus?.unfocus();
    await _settle(tester);
    expect(await rig.docs(), isEmpty);

    await tester.tap(name);
    await tester.enterText(name, '  Big Monstera  ');
    FocusManager.instance.primaryFocus?.unfocus();
    await _settle(tester);
    final docs = await rig.docs();
    expect(docs, hasLength(1));
    expect(docs.single['type'], 'edit');
    expect(docs.single['payload'], {
      'plant': _monstera,
      'common_name': 'Big Monstera',
    });

    final notes = find.byKey(const ValueKey('about-notes'));
    await tester.tap(notes);
    await tester.enterText(notes, 'North window');
    FocusManager.instance.primaryFocus?.unfocus();
    await _settle(tester);
    final all = await rig.docs();
    expect(all, hasLength(2));
    expect(
      all.map((d) => d['payload']),
      anyElement(equals({'plant': _monstera, 'notes': 'North window'})),
    );
  });

  testWidgets('Reminders switch sends set_schedule', (tester) async {
    final rig = await _pump(tester);
    await _scrollTo(tester, find.text('Reminders'));
    await tester.tap(find.byType(Switch));
    await _settle(tester);
    final docs = await rig.docs();
    expect(docs.single['payload'], {
      'plant': _monstera,
      'reminders_enabled': false,
    });
  });

  for (final width in [375.0, 320.0]) {
    testWidgets('text_scale_1_5_no_overflow at $width pt', (tester) async {
      await _pump(tester, textScale: 1.5, size: Size(width, 812));
      expect(tester.takeException(), isNull);
      await _scrollTo(tester, find.text('Keep or dismiss'));
      expect(tester.takeException(), isNull);
      await _scrollTo(tester, find.text('Reminders'));
      expect(tester.takeException(), isNull);
      await _scrollToEnd(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('dark theme renders without errors', (tester) async {
    await _pump(tester, brightness: Brightness.dark);
    await _scrollToEnd(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('controls meet the 44 pt tap target', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await _scrollTo(tester, find.text('Keep or dismiss'));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await _scrollTo(tester, find.text('Reminders'));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    handle.dispose();
  });
}
