import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/forum/widgets/forum_stats_grid.dart';

import '../support/forum_test_support.dart';

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  group('ForumBadgeChips', () {
    testWidgets('one chip per badge with the description as tooltip', (
      tester,
    ) async {
      await _pump(
        tester,
        ForumBadgeChips(
          badges: [
            badge(name: 'Botanist', description: 'Shared 10 identifications'),
            badge(slug: 'helper', name: 'Helper', description: ''),
          ],
        ),
      );

      expect(find.byType(Chip), findsNWidgets(2));
      expect(find.text('Botanist'), findsOneWidget);
      expect(find.text('Helper'), findsOneWidget);
      expect(find.byTooltip('Shared 10 identifications'), findsOneWidget);
      // No description → the name is the tooltip, never an empty bubble.
      expect(find.byTooltip('Helper'), findsOneWidget);
    });

    testWidgets('renders nothing for no badges', (tester) async {
      await _pump(tester, const ForumBadgeChips(badges: []));
      expect(find.byType(Chip), findsNothing);
    });
  });
}
