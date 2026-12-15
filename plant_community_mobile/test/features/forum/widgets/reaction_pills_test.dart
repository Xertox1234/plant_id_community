import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/forum/widgets/reaction_pills.dart';

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
}

void main() {
  group('ReactionPills semantics (F36)', () {
    testWidgets('a pill announces "like 3" once, not the emoji and count '
        'again', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        ReactionPills(
          counts: const {'like': 3},
          reacted: const [],
          onReact: (_) {},
        ),
      );

      expect(find.bySemanticsLabel('like 3'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('👍')), findsNothing);
      handle.dispose();
    });

    testWidgets('a tappable pill keeps its tap action for screen readers', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final taps = <String>[];
      await _pump(
        tester,
        ReactionPills(
          counts: const {'like': 3},
          reacted: const ['like'],
          onReact: taps.add,
        ),
      );

      final pill = find.bySemanticsLabel('like 3');
      expect(
        tester.getSemantics(pill),
        isSemantics(
          label: 'like 3',
          isButton: true,
          isSelected: true,
          hasTapAction: true,
        ),
      );
      tester.semantics.tap(find.semantics.byLabel('like 3'));
      expect(taps, ['like']);
      handle.dispose();
    });

    testWidgets('a display-only pill has no tap action', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        const ReactionPills(counts: {'like': 3}, reacted: []),
      );

      expect(
        tester.getSemantics(find.bySemanticsLabel('like 3')),
        isSemantics(label: 'like 3', isButton: false, hasTapAction: false),
      );
      handle.dispose();
    });
  });
}
