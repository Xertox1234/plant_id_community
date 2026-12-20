import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/home/widgets/due_pager.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';

import 'support/home_test_support.dart';

class _Outbox implements MyPlantsOutbox {
  final sent = <PlantAction>[];
  final undone = <String>[];

  @override
  String send(PlantAction a, {Duration undoWindow = Duration.zero}) {
    sent.add(a);
    return 'action-${sent.length}';
  }

  @override
  bool undo(String actionId) {
    undone.add(actionId);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _now = DateTime(2026, 12, 19, 10);
DateTime _inDays(int n) => DateTime(2026, 12, 19 + n, 17);

DueCare _due(
  String id, {
  String common = 'Monstera',
  String latin = 'Monstera deliciosa',
  int days = 0,
  bool feeding = false,
  int? wateringDays,
}) {
  final task = feeding ? feed(_inDays(days)) : water(_inDays(days));
  return DueCare(
    plant: plant(
      id,
      common: common,
      latin: latin,
      wateringDays: wateringDays,
      tasks: [task],
    ),
    task: task,
  );
}

Widget _pager(
  List<DueCare> due, {
  HomeNav? nav,
  _Outbox? outbox,
  double textScale = 1,
  Brightness brightness = Brightness.light,
}) => wrapHome(
  Padding(
    padding: const EdgeInsets.all(20),
    child: Align(
      alignment: Alignment.topCenter,
      child: DuePager(due: due, now: _now),
    ),
  ),
  nav: nav,
  textScale: textScale,
  brightness: brightness,
  overrides: [myPlantsOutboxProvider.overrideWithValue(outbox ?? _Outbox())],
);

Finder _card(String id, [String type = 'watering']) =>
    find.byKey(ValueKey('due-$id-$type'));

void main() {
  testWidgets('no tasks: nothing', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_pager(const []));
    expect(tester.getSize(find.byType(DuePager)).height, 0);
  });

  testWidgets('one task: full-width card, no page dots', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_pager([_due('m')]));
    expect(tester.getSize(_card('m')).width, 393 - 40);
    expect(find.byKey(DuePager.dotsKey), findsNothing);
  });

  testWidgets('three tasks: pager with three dots, next card peeks', (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(
      _pager([_due('a'), _due('b', common: 'Pothos'), _due('c')]),
    );
    expect(find.byKey(DuePager.dotsKey), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(DuePager.dotsKey),
        matching: find.byType(AnimatedContainer),
      ),
      findsNWidgets(3),
    );
    expect(tester.getTopLeft(_card('b')).dx, lessThan(393 - 20));
    expect(tester.getSize(_card('a')).width, lessThan(393 - 40));
  });

  testWidgets('card is no taller than 404 at text scale 1', (tester) async {
    setPhone(tester, width: 430, height: 932);
    await tester.pumpWidget(_pager([_due('m')]));
    expect(tester.getSize(_card('m')).height, 404);
  });

  testWidgets('chip shows dueLabel text', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_pager([_due('m')]));
    expect(find.text('Today'), findsOneWidget);
    await tester.pumpWidget(_pager([_due('m', days: -2)]));
    expect(find.text('2 days late'), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    testWidgets('chip text has 4.5:1 contrast, ${brightness.name}', (
      tester,
    ) async {
      setPhone(tester);
      for (final days in [0, -2]) {
        await tester.pumpWidget(
          _pager([_due('m', days: days)], brightness: brightness),
        );
        final chip = tester.widget<DecoratedBox>(find.byKey(DuePager.chipKey));
        final fill = (chip.decoration as BoxDecoration).color!;
        final label = tester.widget<Text>(
          find.descendant(
            of: find.byKey(DuePager.chipKey),
            matching: find.byType(Text),
          ),
        );
        expect(contrast(label.style!.color!, fill), greaterThanOrEqualTo(4.5));
      }
    });
  }

  testWidgets('interval line shows when known', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_pager([_due('m', wateringDays: 9)]));
    expect(find.text('Water every 9 days'), findsOneWidget);
    await tester.pumpWidget(_pager([_due('m')]));
    expect(find.textContaining('Every'), findsNothing);
  });

  testWidgets('latin name is hidden when it is the name shown', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_pager([_due('m', common: '', latin: 'Ficus')]));
    expect(find.text('Ficus'), findsOneWidget);
  });

  testWidgets('button reads Log watering, or Log feeding for fertilizing', (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(_pager([_due('m')]));
    expect(find.widgetWithText(FilledButton, 'Log watering'), findsOneWidget);
    await tester.pumpWidget(_pager([_due('m', feeding: true)]));
    expect(find.widgetWithText(FilledButton, 'Log feeding'), findsOneWidget);
  });

  testWidgets('Watered sends LogCare through the outbox', (tester) async {
    setPhone(tester);
    final outbox = _Outbox();
    await tester.pumpWidget(_pager([_due('m')], outbox: outbox));
    await tester.tap(find.text('Log watering'));
    await tester.pump();
    final sent = outbox.sent.single as LogCare;
    expect(sent.plant, 'm');
    expect(sent.activity, 'watering');
    expect(find.text('Watered Monstera'), findsOneWidget);
    // Let the undo window's timer end.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('card tap opens the plant', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_pager([_due('m')], nav: nav));
    await tester.tap(find.text('Monstera'));
    await tester.pumpAndSettle();
    expect(nav.location, '/my-plants/m');
  });

  testWidgets('semantics label names plant and task', (tester) async {
    setPhone(tester);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_pager([_due('m'), _due('p', days: -2)]));
    expect(
      find.bySemanticsLabel('Monstera, watering due today'),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('button is at least 44 high', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_pager([_due('m')]));
    expect(
      tester.getSize(find.byType(FilledButton)).height,
      greaterThanOrEqualTo(44),
    );
  });

  testWidgets(
    'no photo, empty common name, 40-char latin, text scale 1.5, width 375: '
    'no overflow',
    (tester) async {
      setPhone(tester, width: 375, height: 812);
      final long = 'Zamioculcas zamiifolia variegata longname';
      expect(long.length, greaterThanOrEqualTo(40));
      for (final list in [
        [_due('z', common: '', latin: long, wateringDays: 14)],
        [
          _due('z', common: '', latin: long, wateringDays: 14, days: -12),
          _due('y', common: '', latin: long, feeding: true),
        ],
      ]) {
        await tester.pumpWidget(_pager(list, textScale: 1.5));
        expect(tester.takeException(), isNull);
        final name = tester.widget<Text>(find.text(long).first);
        expect(name.maxLines, 1);
        expect(name.overflow, TextOverflow.ellipsis);
      }
    },
  );

  testWidgets(
    'list shrinking from 3 to 1 to 0 while on page 3 does not throw',
    (tester) async {
      setPhone(tester);
      final three = [_due('a'), _due('b'), _due('c')];
      final list = ValueNotifier<List<DueCare>>(three);
      addTearDown(list.dispose);
      await tester.pumpWidget(
        wrapHome(
          Padding(
            padding: const EdgeInsets.all(20),
            child: Align(
              alignment: Alignment.topCenter,
              child: ValueListenableBuilder(
                valueListenable: list,
                builder: (_, due, _) => DuePager(due: due, now: _now),
              ),
            ),
          ),
          overrides: [myPlantsOutboxProvider.overrideWithValue(_Outbox())],
        ),
      );
      for (var i = 0; i < 2; i++) {
        await tester.drag(find.byType(PageView), const Offset(-300, 0));
        await tester.pumpAndSettle();
      }
      expect(tester.getTopLeft(_card('c')).dx, lessThan(100));
      expect(
        tester.state<ConsumerState<DuePager>>(find.byType(DuePager)),
        isNotNull,
      );
      list.value = [three[0], three[1]];
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getTopLeft(_card('b')).dx, lessThan(100));
      // The active dot follows the page that is now showing.
      final dots = tester.widgetList<AnimatedContainer>(
        find.descendant(
          of: find.byKey(DuePager.dotsKey),
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect(dots.last.constraints!.maxWidth, greaterThan(6));
      list.value = [three[0]];
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_card('a'), findsOneWidget);
      list.value = const [];
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // Growing again starts from the first card.
      list.value = three;
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(_card('a')).dx, 20);
    },
  );
}
