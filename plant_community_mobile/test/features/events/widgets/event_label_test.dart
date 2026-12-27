import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/events/widgets/event_parts.dart';

import '../../home/support/home_test_support.dart' show contrast;
import '../support/phone_matrix.dart';

void main() {
  for (final brightness in Brightness.values) {
    for (final kind in EventLabelKind.values) {
      testWidgets('${kind.text} reads at 4.5:1 on a card, ${brightness.name}', (
        tester,
      ) async {
        await pumpOnPhone(tester, (
          width: 393,
          scale: 1,
          brightness: brightness,
        ), EventLabel(kind));
        final label = find.byType(EventLabel);
        final box = tester.widget<DecoratedBox>(
          find.descendant(of: label, matching: find.byType(DecoratedBox)),
        );
        final fill = (box.decoration as BoxDecoration).color!;
        final words = tester.widget<Text>(find.text(kind.text)).style!.color!;
        final canopy = tester.element(label).canopy;
        for (final stop in canopy.gradCard) {
          // The card alone, and under the brightest of its sweep.
          for (final card in [stop, Color.alphaBlend(canopy.sweep, stop)]) {
            expect(
              contrast(words, Color.alphaBlend(fill, card)),
              greaterThanOrEqualTo(4.5),
            );
          }
        }
        if (kind.icon != null) {
          final icon = find.descendant(
            of: label,
            matching: find.byIcon(kind.icon!),
          );
          expect(tester.widget<Icon>(icon).color, words);
        }
      });
    }
  }
}
