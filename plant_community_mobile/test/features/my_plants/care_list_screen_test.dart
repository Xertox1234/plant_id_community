import 'package:dio/dio.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/my_plants/care_list_screen.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart'
    show SeenRejectionsStore;
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/providers.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';

const _uid = 'u1';
const _monstera = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a51';
const _lily = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a52';
const _pothos = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a53';
const _snake = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a54';

/// Noon local time on Friday, Dec 18 2026.
final _now = DateTime(2026, 12, 18, 12);

String _at(int dayOffset) =>
    DateTime(2026, 12, 18 + dayOffset, 9).toUtc().toIso8601String();

Map<String, Map<String, dynamic>> _mirror() => {
  _monstera: {
    'common_name': 'Monstera',
    'scientific_name': 'Monstera deliciosa',
    'health': {'status': 'healthy', 'label': 'Healthy'},
    'care': {'watering_days': 7},
    'next_tasks': [
      {'task_type': 'watering', 'scheduled_date': _at(0)},
      {'task_type': 'fertilizing', 'scheduled_date': _at(12)},
    ],
    'recent_care': [
      {
        'uuid': 'c1',
        'activity_type': 'watering',
        'log_date': _at(-3),
        'notes': '',
      },
      // Older than a week: not in Done.
      {
        'uuid': 'c0',
        'activity_type': 'watering',
        'log_date': _at(-10),
        'notes': '',
      },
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
    'recent_care': [
      {
        'uuid': 'c2',
        'activity_type': 'fertilizing',
        'log_date': _at(-1),
        'notes': '',
      },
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
    'scientific_name': 'Dracaena trifasciata',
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

class _Rig {
  _Rig(this.db, this.router);
  final FakeFirebaseFirestore db;
  final GoRouter router;

  Future<List<Map<String, dynamic>>> actions() async => [
    for (final d
        in (await db
                .collection('users')
                .doc(_uid)
                .collection('my_plants_actions')
                .get())
            .docs)
      d.data(),
  ];
}

Future<_Rig> _pump(
  WidgetTester tester, {
  String location = '/my-plants/care',
  double textScale = 1,
  Brightness brightness = Brightness.light,
  Future<void> Function(FakeFirebaseFirestore db)? seed,
  String? uid = _uid,
}) async {
  tester.view.physicalSize = const Size(375, 812) * 3;
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final db = FakeFirebaseFirestore();
  final user = db.collection('users').doc(_uid);
  for (final e in _mirror().entries) {
    await user.collection('my_plants').doc(e.key).set(e.value);
  }
  await seed?.call(db);
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: AppRoutes.myPlants,
        builder: (_, _) => const Text('my plants list'),
        routes: [
          GoRoute(
            path: 'care',
            builder: (_, state) => CareListScreen(
              initialTab: careTabFromParam(state.uri.queryParameters['tab']),
            ),
          ),
          GoRoute(
            path: ':uuid',
            builder: (_, state) =>
                Text('plant ${state.pathParameters['uuid']}'),
          ),
        ],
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
        seenRejectionsStoreProvider.overrideWithValue(_MemoryStore()),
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
  await _settle(tester);
  return _Rig(db, router);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Finder _check(String uuid, CareType type) =>
    find.byKey(ValueKey('care-check-$uuid-${type.name}'));

void main() {
  testWidgets('groups_late_today_this_week', (tester) async {
    await _pump(tester);

    expect(find.text('Care'), findsOneWidget);
    expect(find.text('Today · 2'), findsOneWidget);
    expect(find.text('Upcoming'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(find.text('LATE'), findsOneWidget);
    expect(find.text('TODAY'), findsOneWidget);
    expect(find.text('Water · was due yesterday'), findsOneWidget);
    expect(find.text('Water · every 7 days'), findsOneWidget);
    // Not due yet: not on Today.
    expect(find.text('Snake plant'), findsNothing);

    await tester.tap(find.text('Upcoming'));
    await _settle(tester);
    expect(find.text('THIS WEEK'), findsOneWidget);
    expect(find.text('LATER'), findsOneWidget);
    expect(find.text('Water · Mon, Dec 21'), findsOneWidget);
    expect(find.text('Water · Wed, Dec 30'), findsOneWidget);
    expect(find.text('Fertilize · Wed, Dec 30'), findsOneWidget);
    // Upcoming rows have no checkbox.
    expect(_check(_pothos, CareType.watering), findsNothing);
    // Due ones are not upcoming.
    expect(find.text('Peace lily'), findsNothing);
  });

  testWidgets('tab_param_opens_that_tab_and_unknown_means_today', (
    tester,
  ) async {
    expect(careTabFromParam('upcoming'), CareTab.upcoming);
    expect(careTabFromParam('done'), CareTab.done);
    expect(careTabFromParam('today'), CareTab.today);
    expect(careTabFromParam('nonsense'), CareTab.today);
    expect(careTabFromParam(null), CareTab.today);

    await _pump(tester, location: '/my-plants/care?tab=upcoming');
    expect(find.text('THIS WEEK'), findsOneWidget);
  });

  testWidgets('done_tab_lists_last_7_days_newest_first', (tester) async {
    await _pump(tester, location: '/my-plants/care?tab=done');

    expect(find.text('Fertilized · yesterday'), findsOneWidget);
    expect(find.text('Watered · Tue, Dec 15'), findsOneWidget);
    // The 10-day-old entry is out.
    expect(find.text('Watered · Mon, Dec 7'), findsNothing);
    final lily = tester.getTopLeft(find.text('Peace lily')).dy;
    final monstera = tester.getTopLeft(find.text('Monstera')).dy;
    expect(lily, lessThan(monstera));
  });

  testWidgets('an open check box is an enabled, tappable checkbox', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);

    // iOS read the open box as NotEnabled ("dimmed") while it was tappable.
    expect(
      tester.getSemantics(_check(_lily, CareType.watering)),
      isSemantics(
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
        hasCheckedState: true,
        isChecked: false,
        isButton: true,
      ),
    );

    // Held for undo (shown on Done): checked, and no longer actionable.
    await tester.tap(_check(_lily, CareType.watering));
    await _settle(tester);
    await tester.tap(find.text('Done'));
    await _settle(tester);
    expect(
      tester.getSemantics(_check(_lily, CareType.watering)),
      isSemantics(
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
        isChecked: true,
      ),
    );
    await tester.pump(const Duration(seconds: 6));
    await _settle(tester);
    handle.dispose();
  });

  testWidgets('check_then_undo_writes_nothing', (tester) async {
    final rig = await _pump(tester);

    await tester.tap(_check(_lily, CareType.watering));
    await _settle(tester);
    expect(find.text('Today · 1'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pump(const Duration(seconds: 6));
    await _settle(tester);

    expect(await rig.actions(), isEmpty);
    expect(find.text('Today · 2'), findsOneWidget);
    expect(find.text('Peace lily'), findsOneWidget);
  });

  testWidgets('check_without_undo_writes_one_log_care_after_4s', (
    tester,
  ) async {
    final rig = await _pump(tester);

    // A second tap in the same frame must not queue a second write.
    await tester.tap(_check(_lily, CareType.watering));
    await tester.tap(_check(_lily, CareType.watering));
    await _settle(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(await rig.actions(), isEmpty);

    await tester.pump(const Duration(milliseconds: 1500));
    await _settle(tester);

    final actions = await rig.actions();
    expect(actions, hasLength(1));
    expect(actions.single['type'], 'log_care');
    expect(actions.single['payload'], {'plant': _lily, 'activity': 'watering'});
    // The row stays off Today once written (it awaits the server).
    expect(find.text('Today · 1'), findsOneWidget);
    expect(find.text('Peace lily'), findsNothing);
  });

  testWidgets('checked_row_shows_in_done_while_undo_window_is_open', (
    tester,
  ) async {
    await _pump(tester);

    await tester.tap(_check(_monstera, CareType.watering));
    await _settle(tester);
    await tester.tap(find.text('Done'));
    await _settle(tester);

    expect(find.text('Watered · just now'), findsOneWidget);
  });

  testWidgets('two_checks_in_a_row_each_write_once', (tester) async {
    final rig = await _pump(tester);

    await tester.tap(_check(_lily, CareType.watering));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(_check(_monstera, CareType.watering));
    // The first one's own 4 s ends while the second bar is showing.
    await tester.pump(const Duration(milliseconds: 3200));
    await _settle(tester);
    expect(await rig.actions(), hasLength(1));

    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);
    final plants = (await rig.actions())
        .map((a) => (a['payload'] as Map)['plant'])
        .toSet();
    expect(plants, {_lily, _monstera});
  });

  testWidgets('leaving_the_page_writes_the_held_log_at_once', (tester) async {
    final rig = await _pump(tester);

    await tester.tap(_check(_lily, CareType.watering));
    await _settle(tester);
    expect(await rig.actions(), isEmpty);

    rig.router.go('/my-plants');
    await _settle(tester);

    final actions = await rig.actions();
    expect(actions, hasLength(1));
    expect(actions.single['payload'], {'plant': _lily, 'activity': 'watering'});
    // Nothing is left to fire later.
    await tester.pump(const Duration(seconds: 6));
    expect(await rig.actions(), hasLength(1));
  });

  testWidgets('tap_plant_opens_plant_route', (tester) async {
    await _pump(tester);

    await tester.tap(find.text('Peace lily'));
    await _settle(tester);

    expect(find.text('plant $_lily'), findsOneWidget);
  });

  testWidgets('empty_today_says_nothing_due', (tester) async {
    await _pump(
      tester,
      seed: (db) async {
        final plants = db.collection('users').doc(_uid).collection('my_plants');
        for (final id in [_lily, _monstera]) {
          await plants.doc(id).update({
            'next_tasks': [
              {'task_type': 'watering', 'scheduled_date': _at(5)},
            ],
          });
        }
      },
    );

    expect(find.text('Nothing needs care today.'), findsOneWidget);
    expect(find.text('Today · 0'), findsOneWidget);
  });

  testWidgets('signed out: the sign-in prompt, never "nothing due"', (
    tester,
  ) async {
    await _pump(tester, uid: null);

    expect(find.text('Sign in to see your plants'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('Nothing needs care today.'), findsNothing);
  });

  for (final dark in [false, true]) {
    for (final tab in ['today', 'upcoming', 'done']) {
      testWidgets('no_overflow_at_1_5x_text_${dark ? 'dark' : 'light'}_$tab', (
        tester,
      ) async {
        await _pump(
          tester,
          location: '/my-plants/care?tab=$tab',
          textScale: 1.5,
          brightness: dark ? Brightness.dark : Brightness.light,
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Care'), findsOneWidget);
      });
    }
  }

  testWidgets('tap_targets_are_at_least_44', (tester) async {
    await _pump(tester);
    final box = tester.getSize(_check(_lily, CareType.watering));
    expect(box.width, greaterThanOrEqualTo(44));
    expect(box.height, greaterThanOrEqualTo(44));
    final tab = tester.getSize(find.text('Upcoming').first);
    final seg = tester.getSize(
      find.ancestor(
        of: find.text('Upcoming'),
        matching: find.byKey(const ValueKey('care-tab-upcoming')),
      ),
    );
    expect(seg.height, greaterThanOrEqualTo(44));
    expect(tab.height, greaterThan(0));
  });
}
