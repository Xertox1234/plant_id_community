import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/screens/care_list_screen.dart';
import 'package:plant_community_mobile/features/my_plants/widgets/due_row.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';

import 'support/my_plants_test_support.dart';

const _snakeId = '5c6d7e8f-9a0b-4c1d-8e2f-3a4b5c6d7e8f';
const _queenId = '1d2e3f4a-5b6c-4d7e-8f9a-0b1c2d3e4f5a';
const _lilyId = '2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b';

/// The phone's clock in every test: 09:00 local on Friday, Dec 18. Due
/// dates are built in local time too, so the day maths holds in any zone.
final _morning = DateTime(2026, 12, 18, 9);

String _iso(DateTime local) => local.toUtc().toIso8601String();

Map<String, dynamic> _task(String type, DateTime local) => {
  'task_type': type,
  'scheduled_date': _iso(local),
};

Map<String, dynamic> _plant(
  String uuid,
  String name,
  List<Map<String, dynamic>> tasks, {
  List<Map<String, dynamic>> recentCare = const [],
  int? wateringDays = 7,
}) => mirrorDoc(
  uuid: uuid,
  commonName: name,
  scientificName: '$name sp.',
  photoUrl: null,
  nextTasks: tasks,
  recentCare: recentCare,
  wateringDays: wateringDays,
);

/// Pothos was due late yesterday evening; Snake plant 3 days ago; Monstera
/// today. Queen is due in exactly 7 days, Lily in 8 and (feeding) 14, and
/// Monstera's feeding in 15 days, past the Care list's two weeks.
List<Map<String, dynamic>> _plants() => [
  _plant(monsteraId, 'Monstera', [
    _task('watering', DateTime(2026, 12, 18, 17)),
    _task('fertilizing', DateTime(2027, 1, 2, 17)),
  ]),
  _plant(pothosId, 'Pothos', [
    _task('watering', DateTime(2026, 12, 17, 23, 30)),
  ]),
  _plant(_snakeId, 'Snake plant', [
    _task('watering', DateTime(2026, 12, 15, 9)),
  ]),
  _plant(_queenId, "Epipremnum aureum 'Marble Queen'", [
    _task('watering', DateTime(2026, 12, 25, 8)),
  ]),
  _plant(_lilyId, 'Peace lily', [
    _task('watering', DateTime(2026, 12, 26, 8)),
    _task('fertilizing', DateTime(2027, 1, 1, 20)),
  ]),
];

class _Rig {
  _Rig(this.tester);

  final WidgetTester tester;
  final firestore = FakeFirebaseFirestore();
  final api = FlushApi();
  DateTime clock = _morning;
  final haptics = <String>[];

  Future<void> pump({
    List<Map<String, dynamic>> plants = const [],
    String location = AppRoutes.careList,
    Size size = const Size(375, 2400),
    double textScale = 1,
    bool use24h = false,
  }) async {
    for (final p in plants) {
      await firestore
          .collection('users')
          .doc(uid)
          .collection('my_plants')
          .doc(p['uuid'] as String)
          .set(p);
    }
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add('${call.arguments}');
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final router = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(
          path: AppRoutes.careList,
          builder: (_, s) => CareListScreen(
            initialTab: CareListScreen.tabOf(s.uri),
            now: () => clock,
          ),
        ),
        GoRoute(
          path: AppRoutes.myPlant,
          builder: (_, s) => Text('plant page ${s.pathParameters['uuid']}'),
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
          myPlantsClockProvider.overrideWithValue(() => clock),
        ],
        child: MaterialApp.router(
          theme: AppTheme.build(Brightness.light, AppDensity.cozy),
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              alwaysUse24HourFormat: use24h,
            ),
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

  Future<void> openTab(String label) async {
    await tester.tap(find.byKey(CareListScreen.tabKey(label)));
    await settle(tester);
  }
}

Finder _inGroup(String group, String text) => find.descendant(
  of: find.byKey(CareListScreen.groupKey(group)),
  matching: find.text(text),
);

/// The names in [group], top to bottom.
List<String> _namesIn(WidgetTester tester, String group, List<String> all) {
  final found = [
    for (final n in all)
      if (tester.any(_inGroup(group, n))) n,
  ];
  found.sort(
    (a, b) => tester
        .getTopLeft(_inGroup(group, a))
        .dy
        .compareTo(tester.getTopLeft(_inGroup(group, b)).dy),
  );
  return found;
}

const _names = [
  'Monstera',
  'Pothos',
  'Snake plant',
  "Epipremnum aureum 'Marble Queen'",
  'Peace lily',
];

void main() {
  testWidgets('groups late, today, this week, later by local date', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _plants());

    expect(find.text('Today · 3'), findsOneWidget);
    expect(find.text('LATE'), findsOneWidget);
    expect(find.text('TODAY'), findsOneWidget);
    // Oldest first.
    expect(_namesIn(tester, 'late', _names), ['Snake plant', 'Pothos']);
    expect(_namesIn(tester, 'today', _names), ['Monstera']);
    expect(_inGroup('late', 'Water · was due yesterday'), findsOneWidget);
    expect(_inGroup('late', 'Water · 3 days late'), findsOneWidget);
    expect(_inGroup('today', 'Water · every 7 days'), findsOneWidget);

    await rig.openTab('upcoming');
    expect(find.text('THIS WEEK'), findsOneWidget);
    expect(find.text('LATER'), findsOneWidget);
    expect(_namesIn(tester, 'week', _names), [
      "Epipremnum aureum 'Marble Queen'",
    ]);
    expect(_inGroup('week', 'Water · Fri, Dec 25'), findsOneWidget);
    expect(_inGroup('later', 'Water · Sat, Dec 26'), findsOneWidget);
    expect(_inGroup('later', 'Fertilize · Fri, Jan 1'), findsOneWidget);
    // Monstera's feeding is 15 days out: not on the list.
    expect(find.text('Fertilize · Sat, Jan 2'), findsNothing);
    expect(
      find.byKey(DueRow.doneKeyFor(_queenId, 'watering')),
      findsNothing,
      reason: 'upcoming rows have no check box',
    );
  });

  testWidgets('check sends log_care after window and row moves to Done', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _plants());

    await tester.tap(find.byKey(DueRow.doneKeyFor(pothosId, 'watering')));
    await settle(tester);
    expect(rig.haptics, [
      'HapticFeedbackType.lightImpact',
    ], reason: 'a short buzz');
    expect(find.text('Watered Pothos'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect(find.text('Today · 2'), findsOneWidget, reason: 'count ticks');
    expect(await rig.actionDocs(), isEmpty, reason: 'held for the undo');

    // The row slides out in place, then it is gone from Late.
    const leaving = ValueKey('care-leaving-$pothosId/watering');
    expect(find.byKey(leaving), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(leaving), findsNothing);
    expect(_inGroup('late', 'Pothos'), findsNothing);

    await tester.pump(const Duration(seconds: 4));
    await settle(tester);
    final doc = (await rig.actionDocs()).single;
    expect(doc['type'], 'log_care');
    expect(doc['payload'], {'plant': pothosId, 'activity': 'watering'});

    await rig.openTab('done');
    expect(_inGroup('done', 'Pothos'), findsOneWidget);
    // 12-hour, as this test's MediaQuery says; CLDR puts a narrow no-break
    // space before AM.
    expect(_inGroup('done', 'Watered · Fri 9:00\u202fAM'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('undo keeps row in Today and sends nothing', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _plants());

    await tester.tap(find.byKey(DueRow.doneKeyFor(monsteraId, 'watering')));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(_inGroup('today', 'Monstera'), findsNothing);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(_inGroup('today', 'Monstera'), findsOneWidget);
    expect(find.text('Today · 3'), findsOneWidget);

    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(await rig.actionDocs(), isEmpty);
    expect(_inGroup('today', 'Monstera'), findsOneWidget);
  });

  testWidgets('undo after the app went inactive says it is already saved', (
    tester,
  ) async {
    // An iOS permission dialog, Control Center or Face ID makes the app
    // inactive while the snack bar is up: the held log is written then, so
    // Undo can no longer take it back and must not pretend to.
    final rig = _Rig(tester);
    await rig.pump(plants: _plants());

    await tester.tap(find.byKey(DueRow.doneKeyFor(monsteraId, 'watering')));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    await tester.tap(find.text('Undo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750));

    expect(find.text('Already saved'), findsOneWidget);
    expect(_inGroup('today', 'Monstera'), findsNothing);
    expect(find.text('Today · 2'), findsOneWidget);
    expect((await rig.actionDocs()).single['type'], 'log_care');
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
  });

  testWidgets('tab query opens Upcoming', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: _plants(),
      location: '${AppRoutes.careList}?tab=upcoming',
    );
    expect(find.text('THIS WEEK'), findsOneWidget);
    expect(find.text('LATE'), findsNothing);

    expect(CareListScreen.tabOf(Uri.parse('/x?tab=done')), 2);
    expect(CareListScreen.tabOf(Uri.parse('/x?tab=today')), 0);
    expect(CareListScreen.tabOf(Uri.parse('/x?tab=nonsense')), 0);
    expect(CareListScreen.tabOf(Uri.parse('/x')), 0);
  });

  testWidgets('empty Today shows "Nothing due today"', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_plants()[3]]);
    expect(find.text('Today · 0'), findsOneWidget);
    expect(find.text('Nothing due today'), findsOneWidget);
  });

  testWidgets('tapping a row opens the plant', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(plants: _plants());
    await tester.tap(_inGroup('today', 'Monstera'));
    await settle(tester);
    expect(find.text('plant page $monsteraId'), findsOneWidget);
  });

  testWidgets('the check box is one semantics node a reader can activate', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final rig = _Rig(tester);
    await rig.pump(plants: _plants());

    for (final tab in ['today', 'upcoming', 'done']) {
      final segment = tester.getSize(find.byKey(CareListScreen.tabKey(tab)));
      expect(segment.height, greaterThanOrEqualTo(44), reason: tab);
      expect(segment.width, greaterThanOrEqualTo(44), reason: tab);
    }
    final box = find.byKey(DueRow.doneKeyFor(pothosId, 'watering'));
    expect(tester.getSize(box).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(box).height, greaterThanOrEqualTo(44));
    final node = tester.getSemantics(box);
    expect(node.label, 'Mark Pothos watered');
    expect(node.childrenCount, 0);
    tester.semantics.tap(find.semantics.byLabel('Mark Pothos watered'));
    await settle(tester);
    expect(find.text('Watered Pothos'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    handle.dispose();
  });

  testWidgets('done times follow the 24-hour setting', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: [
        _plant(
          monsteraId,
          'Monstera',
          [],
          recentCare: [
            {
              'uuid': 'c1',
              'activity_type': 'fertilizing',
              'notes': '',
              'log_date': _iso(DateTime(2026, 12, 15, 21, 14)),
            },
          ],
        ),
      ],
      location: '${AppRoutes.careList}?tab=done',
      use24h: true,
    );
    expect(find.text('Fed · Tue 21:14'), findsOneWidget);
  });

  testWidgets('every tab fits at 375 wide and 200 % text', (tester) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: [
        ..._plants(),
        _plant(
          'a9b8c7d6-e5f4-4a3b-8c2d-1e0f9a8b7c6d',
          'Dracaena trifasciata Laurentii Sansevieria',
          [_task('watering', DateTime(2026, 12, 18, 7))],
          recentCare: [
            {
              'uuid': 'c2',
              'activity_type': 'watering',
              'notes': '',
              'log_date': _iso(DateTime(2026, 12, 16, 9, 14)),
            },
          ],
        ),
      ],
      size: const Size(375, 812),
      textScale: 2,
    );
    expect(tester.takeException(), isNull);
    await rig.openTab('upcoming');
    expect(tester.takeException(), isNull);
    await rig.openTab('done');
    expect(tester.takeException(), isNull);
  });

  testWidgets('at the largest text the three tab labels share one size', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(
      plants: _plants(),
      size: const Size(375, 812),
      textScale: 3.1,
    );
    expect(tester.takeException(), isNull);
    double heightOf(String tab) => tester
        .getRect(
          find.descendant(
            of: find.byKey(CareListScreen.tabKey(tab)),
            matching: find.byType(Text),
          ),
        )
        .height;
    final today = heightOf('today');
    expect(heightOf('upcoming'), moreOrLessEquals(today, epsilon: 0.5));
    expect(heightOf('done'), moreOrLessEquals(today, epsilon: 0.5));
  });

  testWidgets('the day buckets are rebuilt when the app resumes', (
    tester,
  ) async {
    final rig = _Rig(tester);
    await rig.pump(plants: [_plants()[0]]);
    expect(_inGroup('today', 'Monstera'), findsOneWidget);

    rig.clock = DateTime(2026, 12, 19, 8);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(_inGroup('late', 'Water · was due yesterday'), findsOneWidget);
  });
}
