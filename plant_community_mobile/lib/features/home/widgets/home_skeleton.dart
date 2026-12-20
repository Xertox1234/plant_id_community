import 'package:flutter/material.dart';

import '../../../core/theme/green_thumb_extension.dart';
import '../home_motion.dart';

/// Home while the plants load: the shapes of a headline, the hero and a
/// few list rows. No
/// spinner and no words, so nothing flashes for a fast load.
class HomeSkeleton extends StatelessWidget {
  const HomeSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    Widget block({double? width, required double height, double radius = 10}) =>
        Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: ext.surface3,
            borderRadius: BorderRadius.circular(radius),
          ),
        );
    return Semantics(
      label: 'Loading your plants',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FractionallySizedBox(widthFactor: 0.8, child: block(height: 30)),
            const SizedBox(height: 10),
            FractionallySizedBox(widthFactor: 0.5, child: block(height: 30)),
            SizedBox(height: ext.gapY * 3),
            // The hero: photo, name, button.
            AspectRatio(
              aspectRatio: 16 / 10,
              child: block(height: double.infinity, radius: homeRadiusXl),
            ),
            const SizedBox(height: 14),
            FractionallySizedBox(widthFactor: 0.45, child: block(height: 22)),
            const SizedBox(height: 14),
            block(width: double.infinity, height: 48, radius: 24),
            SizedBox(height: ext.gapY * 3),
            // This week's rows.
            for (var i = 0; i < 3; i++) ...[
              Row(
                children: [
                  block(width: 48, height: 48, radius: 14),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: 0.6,
                      child: block(height: 16),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
          ],
        ),
      ),
    );
  }
}
