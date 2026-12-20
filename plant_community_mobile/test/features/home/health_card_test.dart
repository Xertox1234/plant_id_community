import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/home/widgets/health_card.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';

import 'support/home_test_support.dart';

MyPlant _queen({
  String summary = 'Leaf spot on two leaves',
  bool rescan = false,
}) => plant(
  'q',
  common: 'Marble Queen',
  latin: 'Epipremnum aureum',
  status: 'diseased',
  source: 'scan',
  summary: summary,
  rescans: [if (rescan) const PendingRescan(scanUuid: 's1')],
);

Widget _card(MyPlant p, {int others = 0, HomeNav? nav, double textScale = 1}) =>
    wrapHome(
      SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: HealthCard(plant: p, others: others),
      ),
      nav: nav,
      textScale: textScale,
    );

void main() {
  testWidgets('shows the heading, name with label, and summary', (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(_card(_queen()));
    expect(find.text('Needs a look'), findsOneWidget);
    expect(find.text('Marble Queen'), findsOneWidget);
    expect(find.text('Diseased'), findsOneWidget);
    expect(find.text('Leaf spot on two leaves'), findsOneWidget);
  });

  testWidgets('Re-check with a photo opens a diagnosis of this plant', (
    tester,
  ) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_card(_queen(), nav: nav));
    await tester.tap(find.text('Re-check with a photo'));
    await tester.pumpAndSettle();
    expect(nav.location, '/camera?mode=diagnose&plant=q');
  });

  testWidgets('a pending rescan replaces the button', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_card(_queen(rescan: true)));
    expect(find.text('Re-check with a photo'), findsNothing);
    expect(find.text('Re-check in progress'), findsOneWidget);
  });

  testWidgets('others links to My Plants', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_card(_queen(), others: 2, nav: nav));
    await tester.tap(find.text('and 2 more'));
    await tester.pumpAndSettle();
    expect(nav.location, '/my-plants');
  });

  testWidgets('no others, no link', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_card(_queen()));
    expect(find.textContaining('more'), findsNothing);
  });

  testWidgets('an empty summary takes no space', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_card(_queen(summary: '')));
    expect(find.byKey(HealthCard.summaryKey), findsNothing);
  });

  testWidgets('an empty label shows the name alone', (tester) async {
    setPhone(tester);
    final p = plant('x', common: 'Fern', status: '', source: 'manual');
    await tester.pumpWidget(_card(p));
    expect(find.text('Fern'), findsOneWidget);
  });

  testWidgets('holds at 375 wide and text scale 1.5', (tester) async {
    setPhone(tester, width: 375, height: 812);
    final p = plant(
      'z',
      latin: 'Zamioculcas zamiifolia variegata longname',
      status: 'pest_damage',
      source: 'scan',
      summary:
          'Webbing under the leaves and pale stippling on top: likely '
          'spider mites. Isolate it and rinse the leaves.',
    );
    await tester.pumpWidget(_card(p, others: 3, textScale: 1.5));
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(OutlinedButton)).height,
      greaterThanOrEqualTo(44),
    );
  });
}
