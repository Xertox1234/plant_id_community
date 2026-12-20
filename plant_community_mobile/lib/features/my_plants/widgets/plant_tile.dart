import '../species_art.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/canopy_palette.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../services/api_service.dart';
import '../../../shared/widgets/api_image.dart';
import '../../scan/widgets/short_scan_card.dart' show DashedBorderPainter;
import '../models/my_plant.dart';
import 'card_morph_page.dart';

/// One plant in the My Plants grid: a 4:3 photo with the watering badge,
/// then the name, the scientific name in italics, and the health dot.
///
/// The card's rect ([morphKey]) and the photo's rect ([photoKey]) are what
/// the card morph to the expanded plant reads; the screen passes
/// [morphKeyFor] and [photoKeyFor] so the morph can find them by uuid.
/// While its plant's card is in flight ([morphInFlightProvider]) the tile
/// keeps its slot but paints nothing.
class PlantTile extends ConsumerWidget {
  const PlantTile({
    super.key,
    required this.plant,
    required this.onOpen,
    this.morphKey,
    this.photoKey,
    this.now,
  });

  final MyPlant plant;
  final VoidCallback onOpen;
  final GlobalKey? morphKey;
  final GlobalKey? photoKey;

  /// The clock for the watering badge; defaults to [DateTime.now].
  final DateTime Function()? now;

  static final _morphKeys = <String, GlobalKey>{};
  static final _photoKeys = <String, GlobalKey>{};

  /// The card key of the tile of plant [uuid] (one per uuid, kept for the
  /// app's life).
  static GlobalKey morphKeyFor(String uuid) =>
      _morphKeys.putIfAbsent(uuid, () => GlobalKey(debugLabel: 'tile $uuid'));

  /// The photo key of the tile of plant [uuid].
  static GlobalKey photoKeyFor(String uuid) =>
      _photoKeys.putIfAbsent(uuid, () => GlobalKey(debugLabel: 'photo $uuid'));

  /// The tile's corner radius.
  static const radius = AppSpacing.rLg - 2;

  /// The text block's padding, each side.
  static const _bodyInsetX = 11.0;

  static TextStyle get _titleStyle =>
      AppTypography.h3.copyWith(fontSize: 15, height: 1.2);

  static TextStyle get _latinStyle => AppTypography.meta.copyWith(
    fontSize: 12,
    height: 1.25,
    fontStyle: FontStyle.italic,
  );

  /// The name the tile shows: the common name, else the scientific one.
  static String nameOf(MyPlant plant) {
    final latin = plant.scientificName.trim();
    final common = plant.commonName.trim();
    if (common.isNotEmpty) return common;
    return latin.isEmpty ? 'Unnamed plant' : latin;
  }

  /// Whether every word on [plant]'s tile fits on one line in a tile
  /// [tileWidth] wide at the current text size. A word that does not fit
  /// is broken mid-word ("Health / y" at the largest text on a 375-pt
  /// phone), so the grid uses one column instead.
  static bool wordsFit(BuildContext context, MyPlant plant, double tileWidth) {
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final room = tileWidth - 2 * _bodyInsetX;
    bool fits(String text, TextStyle style, double width) {
      for (final word in text.split(RegExp(r'\s+'))) {
        if (word.isEmpty) continue;
        final painter = TextPainter(
          text: TextSpan(text: word, style: style),
          textDirection: direction,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final over = painter.width > width;
        painter.dispose();
        if (over) return false;
      }
      return true;
    }

    final latin = plant.scientificName.trim();
    return fits(nameOf(plant), _titleStyle, room) &&
        fits(latin, _latinStyle, room) &&
        fits(
          plant.health.label,
          HealthDotLabel.textStyle,
          room - HealthDotLabel.leadWidth,
        );
  }

  /// Opens plant [uuid]'s expanded card, morphing from its tile when the
  /// tile is laid out.
  static void open(BuildContext context, String uuid) {
    Rect? rectOf(GlobalKey key) {
      final box = key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize || !box.attached) return null;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    final card = rectOf(morphKeyFor(uuid));
    final photo = rectOf(photoKeyFor(uuid));
    unawaited(
      context.push(
        myPlantPath(uuid),
        extra: card == null || photo == null
            ? null
            : MorphOrigin(card: card, photo: photo, uuid: uuid),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flying = ref.watch(
      morphInFlightProvider.select((f) => f?.uuid == plant.uuid),
    );
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final water = plant.nextTaskOf('watering');
    final at = (now ?? DateTime.now)();
    final badge = water == null ? null : dueLabel(water.scheduledDate, at);
    final late = water != null && daysUntil(water.scheduledDate, at) < 0;
    final latin = plant.scientificName.trim();
    final name = nameOf(plant);
    final showLatin =
        latin.isNotEmpty && latin.toLowerCase() != name.toLowerCase();
    final corners = BorderRadius.circular(radius);

    return Visibility.maintain(
      visible: !flying,
      child: Semantics(
        button: true,
        label: [
          name,
          if (showLatin) latin,
          if (plant.health.label.isNotEmpty) plant.health.label,
          if (badge != null) 'Water: $badge',
        ].join(', '),
        onTap: onOpen,
        excludeSemantics: true,
        child: DecoratedBox(
          key: morphKey,
          decoration: BoxDecoration(
            borderRadius: corners,
            boxShadow: ext.shadow1,
          ),
          child: Material(
            color: ext.surface2,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: corners,
              side: BorderSide(color: ext.line),
            ),
            child: InkWell(
              onTap: onOpen,
              splashColor: ext.leaf.withValues(alpha: 0.10),
              highlightColor: ext.leaf.withValues(alpha: 0.08),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(
                    key: photoKey,
                    aspectRatio: 4 / 3,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        PlantPhoto(plant: plant, iconScale: 0.46),
                        if (badge != null)
                          Positioned(
                            left: 8,
                            top: 8,
                            right: 8,
                            child: Align(
                              alignment: Alignment.topLeft,
                              child: _WaterBadge(label: badge, late: late),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      _bodyInsetX,
                      9,
                      _bodyInsetX,
                      11,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: _titleStyle.copyWith(color: cs.onSurface),
                        ),
                        if (showLatin) ...[
                          const SizedBox(height: 1),
                          Text(
                            latin,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: _latinStyle.copyWith(color: ext.ink3),
                          ),
                        ],
                        if (plant.health.label.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.sm),
                          HealthDotLabel(
                            status: plant.health.status,
                            label: plant.health.label,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// "● Needs attention": the health status as a coloured dot and its label.
class HealthDotLabel extends StatelessWidget {
  const HealthDotLabel({super.key, required this.status, required this.label});

  final String status;
  final String label;

  /// The dot and the gap after it.
  static const leadWidth = 8.0 + 6.0;

  static TextStyle get textStyle =>
      AppTypography.meta.copyWith(fontSize: 12, fontWeight: FontWeight.w500);

  /// Thriving and healthy are well, fair wants a look, struggling is bad.
  static Color colorOf(String status, GreenThumbExtension ext) =>
      switch (status) {
        'thriving' || 'healthy' => ext.statusOk,
        'fair' => ext.statusWarn,
        'struggling' => ext.berry,
        _ => ext.ink3,
      };

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: colorOf(status, ext),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: textStyle.copyWith(color: ext.ink2),
          ),
        ),
      ],
    );
  }
}

/// The watering badge on a tile's photo: "Today", "1 day late", "In 3 days".
class _WaterBadge extends StatelessWidget {
  const _WaterBadge({required this.label, required this.late});

  final String label;
  final bool late;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final color = late ? ext.berry : Theme.of(context).colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: ext.surface2.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.droplet, size: 12, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.meta.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A plant's photo, or a coloured placeholder with a leaf when it has none
/// (or it fails to load). The placeholder's tone comes from a stable hash
/// of the uuid, so a plant keeps its colour across launches and devices.
class PlantPhoto extends ConsumerWidget {
  const PlantPhoto({
    super.key,
    required this.plant,
    this.iconScale = 0.5,
    this.quiet = false,
    this.speciesArt = false,
  });

  final MyPlant plant;

  /// The leaf's size as a share of the photo's width and height.
  final double iconScale;

  /// A placeholder that only tints the surface with the plant's tone. Home
  /// uses it: the full tones are the brightest thing on a dark screen and
  /// the warm ones read as a warning beside care tasks.
  final bool quiet;

  /// Show the bundled drawing of the plant's species, when there is one,
  /// in place of the leaf placeholder. Home uses it.
  final bool speciesArt;

  /// What a species drawing is multiplied by on a dark screen.
  static const darkArtTint = Color(0xFF7F9A8E);

  /// The placeholder tone of plant [uuid].
  static CanopyTileTone toneOf(String uuid) {
    // FNV-1a over the code units: String.hashCode is not guaranteed stable.
    var h = 0x811c9dc5;
    for (final c in uuid.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return CanopyTileTone.values[h % CanopyTileTone.values.length];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = resolvePlantPhotoUrl(
      plant.photoUrl,
      ref.watch(apiServiceProvider).baseUrl,
    );
    if (url == null) return _placeholder(context);
    return ApiImage(
      url: url,
      fit: BoxFit.cover,
      placeholder: (_, _) => _placeholder(context),
      errorWidget: (_, _, _) => _placeholder(context),
    );
  }

  Widget _placeholder(BuildContext context) {
    final art = speciesArt ? speciesArtAsset(plant.scientificName) : null;
    if (art == null) return _leaf(context);
    // The drawings sit on pale paper: on a dark screen that is a glaring
    // slab, so there the whole picture is dimmed to a mid tone.
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Image.asset(
      art,
      fit: BoxFit.cover,
      color: dark ? darkArtTint : null,
      colorBlendMode: dark ? BlendMode.modulate : null,
      excludeFromSemantics: true,
      errorBuilder: (context, _, _) => _leaf(context),
    );
  }

  Widget _leaf(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Quiet tiles share one tone: mixed tints beside photos and drawings
    // read as broken images.
    final tone = (quiet ? CanopyTileTone.sage : toneOf(plant.uuid)).colors;
    final surface = context.canopy.surface3;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: quiet
            ? Color.alphaBlend(
                tone.last.withValues(alpha: dark ? 0.18 : 0.3),
                surface,
              )
            : null,
        gradient: quiet
            ? null
            : LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: tone,
              ),
      ),
      // FittedBox, not a LayoutBuilder: the grid row measures intrinsic
      // heights, which a LayoutBuilder cannot report.
      child: Center(
        child: FractionallySizedBox(
          widthFactor: iconScale,
          heightFactor: iconScale,
          child: FittedBox(
            child: Icon(
              LucideIcons.leaf,
              color: quiet
                  ? Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.55)
                  : CanopyRamp.forest.withValues(alpha: 0.85),
            ),
          ),
        ),
      ),
    );
  }
}

/// The last grid slot: a dashed tile that opens the camera.
class ScanNewPlantTile extends StatelessWidget {
  const ScanNewPlantTile({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(PlantTile.radius);
    return Semantics(
      button: true,
      label: 'Scan a new plant',
      onTap: onTap,
      excludeSemantics: true,
      child: CustomPaint(
        foregroundPainter: DashedBorderPainter(
          color: ext.line2,
          radius: PlantTile.radius,
          stroke: 1.5,
        ),
        child: Material(
          color: ext.surface2.withValues(alpha: 0.45),
          shape: RoundedRectangleBorder(borderRadius: radius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            splashColor: ext.leaf.withValues(alpha: 0.10),
            highlightColor: ext.leaf.withValues(alpha: 0.08),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 150),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: cs.surface,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        LucideIcons.scanLine,
                        size: 20,
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      'Scan a new plant',
                      textAlign: TextAlign.center,
                      style: AppTypography.body.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
