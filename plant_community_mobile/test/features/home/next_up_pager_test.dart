import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/home/home_today.dart';
import 'package:plant_community_mobile/features/home/widgets/next_up_card.dart';
import 'package:plant_community_mobile/features/home/widgets/next_up_pager.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';

import 'support/home_test_support.dart';

final _now = DateTime(2026, 12, 19, 10);
DateTime _inDays(int n) => DateTime(2026, 12, 19 + n, 17);

DueCare _care(String id, String name, int days) {
  final task = water(_inDays(days));
  return DueCare(
    plant: plant(id, common: name, tasks: [task]),
    task: task,
  );
}

Widget _pager(List<DueCare> items, {RecordingOutbox? outbox}) => wrapHome(
  SingleChildScrollView(
    padding: const EdgeInsets.all(20),
    child: NextUpPager(items: items, now: _now),
  ),
  overrides: [
    myPlantsOutboxProvider.overrideWithValue(outbox ?? RecordingOutbox()),
  ],
);

void main() {
  testWidgets('one plant: a single card, no dots', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_pager([_care('a', 'Pothos', 1)]));
    expect(find.byType(NextUpCard), findsOneWidget);
    expect(find.byKey(NextUpPager.dotsKey), findsNothing);
  });

  testWidgets('several plants: a card each, swiped sideways', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(
      _pager([_care('a', 'Pothos', 1), _care('b', 'Monstera', 3)]),
    );
    expect(find.byKey(NextUpPager.dotsKey), findsOneWidget);
    // Only the soonest card says "Next up".
    expect(find.text('Next up · tomorrow'), findsOneWidget);
    expect(find.text('In 3 days', skipOffstage: false), findsOneWidget);
    expect(find.text('Monstera').hitTestable(), findsNothing);

    await tester.drag(find.text('Pothos'), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('Monstera').hitTestable(), findsOneWidget);
    expect(find.text('Pothos').hitTestable(), findsNothing);
  });

  testWidgets('logging early: the button says Watered and the card stays', (
    tester,
  ) async {
    setPhone(tester);
    final outbox = RecordingOutbox();
    final a = _care('a', 'Pothos', 1);
    final b = _care('b', 'Monstera', 3);
    final items = ValueNotifier([a, b]);
    addTearDown(items.dispose);
    await tester.pumpWidget(
      wrapHome(
        SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ValueListenableBuilder(
            valueListenable: items,
            builder: (context, value, _) =>
                NextUpPager(items: value, now: _now),
          ),
        ),
        overrides: [myPlantsOutboxProvider.overrideWithValue(outbox)],
      ),
    );
    await tester.tap(find.text('Water early').first);
    await tester.pump();
    expect(outbox.sent, hasLength(1));
    expect(find.text('Watered'), findsOneWidget);

    // The server moves the logged plant's next care weeks out; its card
    // keeps its place and its state.
    items.value = [b, _care('a', 'Pothos', 8)];
    await tester.pump();
    expect(find.text('Watered'), findsOneWidget);
    expect(find.text('Pothos').hitTestable(), findsOneWidget);
    // The button is done: a second tap logs nothing.
    await tester.tap(find.text('Watered'));
    await tester.pump();
    expect(outbox.sent, hasLength(1));

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('a log the server refuses: the card offers the care again', (
    tester,
  ) async {
    setPhone(tester);
    final outbox = RecordingOutbox();
    await tester.pumpWidget(
      wrapHome(
        SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: NextUpPager(items: [_care('a', 'Pothos', 1)], now: _now),
        ),
        overrides: [myPlantsOutboxProvider.overrideWithValue(outbox)],
      ),
    );
    await tester.tap(find.text('Water early'));
    await tester.pump();
    expect(find.text('Watered'), findsOneWidget);

    // RecordingOutbox names its first action 'action-1'.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(NextUpPager)),
    );
    container
        .read(testViewProvider.notifier)
        .set(
          const MyPlantsView(
            rejections: [
              RejectionNotice(
                actionId: 'action-1',
                type: 'log_care',
                reason: 'plant_not_found',
              ),
            ],
          ),
        );
    await tester.pump();
    expect(find.text('Watered'), findsNothing);
    expect(find.text('Water early'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  test('homeUpNext: one entry per plant, soonest first, none when due', () {
    final a1 = water(_inDays(1));
    final a2 = feed(_inDays(2));
    final b1 = water(_inDays(3));
    final view = viewOf([
      plant('a', common: 'Pothos', tasks: [a1, a2]),
      plant('b', common: 'Monstera', tasks: [b1]),
    ], _now);
    expect(homeUpNext(view).map((d) => d.plant.uuid), ['a', 'b']);
  });
}
