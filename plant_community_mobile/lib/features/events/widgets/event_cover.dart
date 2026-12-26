import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/canopy_palette.dart';
import '../../../core/theme/green_thumb_extension.dart';

/// An event's photo, or its category's icon on the category's tint when there
/// is no photo or it does not load. Decorative: the title beside it says what
/// the event is.
class EventCover extends StatelessWidget {
  const EventCover({
    super.key,
    required this.url,
    required this.categorySlug,
    this.width,
    required this.height,
    this.radius = AppSpacing.rMd,
    this.muted = false,
    this.iconSize = 48,
  });

  final String? url;
  final String categorySlug;

  /// Null to fill the width there is.
  final double? width;
  final double height;
  final double radius;

  /// Faded, for a date that is off.
  final bool muted;

  /// Of the category's icon.
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final photo = url;
    // Admins can add categories: any other slug looks like "other".
    final (icon, tone) = switch (categorySlug) {
      'farmers-market' => (LucideIcons.shoppingBasket, CanopyTileTone.sage),
      'market' => (LucideIcons.tag, CanopyTileTone.orchid),
      'store-promo' => (LucideIcons.store, CanopyTileTone.pollen),
      _ => (LucideIcons.sprout, CanopyTileTone.bloom),
    };
    final tile = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: tone.colors,
        ),
      ),
      child: Center(
        child: Icon(icon, size: iconSize, color: CanopyRamp.abyss),
      ),
    );
    final picture = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: width ?? double.infinity,
        height: height,
        child: photo == null || photo.isEmpty
            ? tile
            : CachedNetworkImage(
                imageUrl: photo,
                fit: BoxFit.cover,
                placeholder: (context, _) =>
                    ColoredBox(color: context.canopy.surface3),
                errorWidget: (_, _, _) => tile,
              ),
      ),
    );
    return ExcludeSemantics(
      child: muted ? Opacity(opacity: 0.45, child: picture) : picture,
    );
  }
}
