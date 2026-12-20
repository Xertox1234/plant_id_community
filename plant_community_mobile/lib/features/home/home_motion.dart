import 'package:flutter/material.dart';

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
/// Home's page colour. In light theme it is warm paper, not Canopy's mint
/// ground: a green page under green cards read as one wash (owner,
/// 2026-12-20). The shared `ground` token is left alone because
/// `canopy_parity_test` holds it equal to the web app's.
Color homeGround(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? Theme.of(context).scaffoldBackgroundColor
    : const Color(0xFFF6F4EE);

/// A Home card's fill: near-white on the paper page in light theme, so
/// cards lift off it; Canopy's `surface2` in dark.
Color homeCard(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    // A step above `surface2`: on the dark page that one sat too close.
    ? const Color(0xFF1A3F38)
    : const Color(0xFFFEFDFA);

/// A Home card's outline and the dividers inside it. Dark theme's `line`
/// all but vanished on the lifted card, so there it is a pale sage.
Color homeLine(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0x3D8EB69B)
    : context.canopy.line;

/// The "Next up" / "Today" chip: pollen. In dark theme a deep ochre with
/// pale text, not the bright fill, which was the brightest thing on screen.
({Color fill, Color ink}) homeChip(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? (fill: const Color(0xFF4D3E17), ink: const Color(0xFFF6DFA6))
    : (
        fill: const Color(0xFFF2D28F),
        ink: Theme.of(context).colorScheme.onSurface,
      );

/// A Home card's shadow: soft and wide in light theme (the hard bottom lip
/// read as a second border on paper); Canopy's own in dark.
List<BoxShadow> homeShadow(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? context.canopy.shadow1
    : const [
        BoxShadow(
          color: Color(0x140B2B26),
          blurRadius: 18,
          offset: Offset(0, 6),
        ),
      ];

/// An action icon's size: it grows with the text beside it, up to 1.3x, so
/// a large-text label does not dwarf its icon.
double homeIconSize(BuildContext context, double base) =>
    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3).scale(base);

class HomeRaised extends StatelessWidget {
  const HomeRaised({super.key, required this.radius, required this.child});

  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      boxShadow: homeShadow(context),
    ),
    child: child,
  );
}
