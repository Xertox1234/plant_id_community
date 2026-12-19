import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/home/widgets/week_list.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';

import 'support/home_test_support.dart';

DueCare _row(String id, String name, int day, {bool feeding = false}) {
  final at = DateTime(2026, 12, day, 17);
  final task = feeding ? feed(at) : water(at);
  return DueCare(
    plant: plant(id, common: name, tasks: [task]),
    task: task,
  );
}

Widget _list(List<DueCare> rows, {HomeNav? nav, double textScale = 1}) =>
    wrapHome(
      SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: WeekList(rows: rows),
      ),
      nav: nav,
      textScale: textScale,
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
