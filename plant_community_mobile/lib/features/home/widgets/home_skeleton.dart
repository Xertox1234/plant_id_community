import 'package:flutter/material.dart';

import '../../../core/theme/green_thumb_extension.dart';
import '../home_motion.dart';

/// Home while the plants load: the shapes of a headline and a due card. No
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
            AspectRatio(
              aspectRatio: 1,
              child: block(height: double.infinity, radius: homeRadiusXl),
            ),
          ],
        ),
      ),
    );
  }
}
