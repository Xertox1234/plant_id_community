import 'package:flutter/widgets.dart';

import '../../core/theme/green_thumb_extension.dart';

/// Home's own motion and shape constants: the theme extension carries no
/// motion or radius tokens.
const homeFade = Duration(milliseconds: 200);
const homeCurve = Curves.easeOutCubic;

/// Canopy radius `lg` and `xl`.
const homeRadiusLg = 22.0;
const homeRadiusXl = 28.0;

/// Lifts a Home card off the page with Canopy's first shadow level. The
/// light theme's cards are close to the page in colour; the border alone
/// does not separate them.
class HomeRaised extends StatelessWidget {
  const HomeRaised({super.key, required this.radius, required this.child});

  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      boxShadow: context.canopy.shadow1,
    ),
    child: child,
  );
}
