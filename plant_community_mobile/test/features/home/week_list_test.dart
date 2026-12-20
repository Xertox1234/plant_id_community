import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/home/widgets/week_list.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';

import 'support/home_test_support.dart';

DueCare _row(String id, String name, int day, {bool feeding = false}) {
  final at = DateTime(2026, 12, day, 17);
  final task = feeding ? feed(at) : water(at);
  return DueCare(
    plant: plant(id, common: name, tasks: [task]),
    task: task,
  );
}

Widget _list(
  List<DueCare> rows, {
  HomeNav? nav,
  double textScale = 1,
  RecordingOutbox? outbox,
}) => wrapHome(
  SingleChildScrollView(
    padding: const EdgeInsets.all(20),
    child: WeekList(rows: rows),
  ),
  nav: nav,
  textScale: textScale,
  overrides: [
    myPlantsOutboxProvider.overrideWithValue(outbox ?? RecordingOutbox()),
  ],
);

void main() {
  final rows = [
    _row('f', 'Fiddle-leaf fig', 22),
    _row('s', 'Snake plant', 24, feeding: true),
  ];

  testWidgets('heading and one row per task', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_list(rows));
    expect(find.text('This week'), findsOneWidget);
    expect(find.text('Fiddle-leaf fig'), findsOneWidget);
    expect(find.text('Water'), findsOneWidget);
    expect(find.text('TUE 22'), findsOneWidget);
    expect(find.text('Snake plant'), findsOneWidget);
    expect(find.text('Feed'), findsOneWidget);
    expect(find.text('THU 24'), findsOneWidget);
  });

  testWidgets('row tap opens the plant', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_list(rows, nav: nav));
    await tester.tap(find.text('Snake plant'));
    await tester.pumpAndSettle();
    expect(nav.location, '/my-plants/s');
  });

  testWidgets('the row button logs that care and does not open the plant', (
    tester,
  ) async {
    setPhone(tester);
    final nav = HomeNav();
    final outbox = RecordingOutbox();
    await tester.pumpWidget(_list(rows, nav: nav, outbox: outbox));
    final button = find.byKey(const ValueKey('week-log-s-fertilizing'));
    expect(tester.getSize(button).width, greaterThanOrEqualTo(44));
    expect(find.widgetWithText(OutlinedButton, 'Water'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Feed'), findsOneWidget);
    expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
    expect(find.byTooltip('Log feeding for Snake plant'), findsOneWidget);
    expect(find.byTooltip('Log watering for Fiddle-leaf fig'), findsOneWidget);
    await tester.tap(button);
    await tester.pump();
    final sent = outbox.sent.single as LogCare;
    expect(sent.plant, 's');
    expect(sent.activity, 'fertilizing');
    expect(find.text('Fed Snake plant'), findsOneWidget);
    expect(nav.location, '/home');
    // Let the Undo snack bar's timer run out.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('each row is at least 44 high', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_list(rows));
    for (final r in rows) {
      final size = tester.getSize(
        find.byKey(ValueKey('week-${r.plant.uuid}-${r.task.taskType}')),
      );
      expect(size.height, greaterThanOrEqualTo(44));
    }
  });

  testWidgets('no rows: nothing', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_list(const []));
    expect(find.text('This week'), findsNothing);
  });

  testWidgets('a long name holds at 375 wide and text scale 1.5', (
    tester,
  ) async {
    setPhone(tester, width: 375, height: 812);
    await tester.pumpWidget(
      _list([
        _row('z', "Zamioculcas zamiifolia 'Raven' variegata longname", 22),
      ], textScale: 1.5),
    );
    expect(tester.takeException(), isNull);
  });
}
