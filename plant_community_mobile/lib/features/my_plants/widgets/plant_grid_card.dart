import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/canopy_palette.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/api_image.dart';
import '../../../shared/widgets/canopy_surfaces.dart';
import '../models/my_plant.dart';
import '../providers.dart';

/// The accent a plant without a photo gets: one of the Canopy tile tones,
/// fixed per plant (from its uuid) so it never changes between visits.
CanopyTileTone accentToneFor(String uuid) =>
    CanopyTileTone.values[uuid.codeUnits.fold<int>(0, (a, b) => a + b) %
        CanopyTileTone.values.length];

/// A plant's accent tile with a leaf: the no-photo stand-in, on the grid
/// card and on the Needs care row's thumbnail. Tile gradients are light in
/// both modes, so the mark is always the dark abyss ink (as [CanopyTile]).
class PlantAccentTile extends StatelessWidget {
  const PlantAccentTile({super.key, required this.uuid, this.child});

  final String uuid;

  /// Laid over the tile (the "Add photo" hint).
  final Widget? child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: accentToneFor(uuid).colors,
      ),
    ),
    child: LayoutBuilder(
      builder: (context, box) => Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Icon(
              LucideIcons.leaf,
              size: box.maxHeight * 0.46,
              color: CanopyRamp.abyss.withValues(alpha: 0.55),
            ),
          ),
          ?child,
        ],
      ),
    ),
  );
}

/// When a plant next needs water, as its photo badge says it: "Today",
/// "1 day late", "In 3 days"; "Watered" while a just-logged watering waits
/// for the server. Null when the plant has no watering task.
({String text, bool late, bool done})? nextWaterBadge(
  MyPlant plant,
  DateTime now,
) {
  final task = plant.nextTasks
      .where((t) => t.type == CareType.watering)
      .firstOrNull;
  if (task == null) return null;
  if (task.awaitingServer) return (text: 'Watered', late: false, done: true);
  final days = dayOffset(task.due, now);
  if (days == 0) return (text: 'Today', late: false, done: false);
  if (days < 0) {
    return (
      text: '${-days} ${days == -1 ? "day" : "days"} late',
      late: true,
      done: false,
    );
  }
  return (
    text: 'In $days ${days == 1 ? "day" : "days"}',
    late: false,
    done: false,
  );
}

/// One plant in the My Plants grid (mockup frame 1): a 4:3 photo with the
/// next-water badge, then the name, the scientific name and the health
/// chip. Tapping it opens the plant's page.
///
/// The photo and the text block are Heroes (`plant-photo-<uuid>`,
/// `plant-head-<uuid>`); the plant page uses the same tags.
class PlantGridCard extends ConsumerWidget {
  const PlantGridCard(this.plant, {super.key});

  final MyPlant plant;

  static const healthChipKey = Key('plant-health-chip');

  static const _padX = 11.0;
  static const _padTop = 9.0;
  static const _padBottom = 11.0;
  static const _chipGap = AppSpacing.sm;

  /// 4:3, landscape: a phone photo of a pot crops well, and a missing
  /// photo leaves a smaller gap than a square would.
  static const photoAspect = 4 / 3;

  static final _nameStyle = AppTypography.h3.copyWith(
    fontSize: 15,
    height: 1.2,
    letterSpacing: 15 * -0.01,
  );
  static final _latinStyle = AppTypography.meta.copyWith(
    fontSize: 12,
    height: 1.25,
    fontStyle: FontStyle.italic,
  );
  static final _chipStyle = AppTypography.meta.copyWith(
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 1.35,
  );

  /// The text block under the photo at the reader's text size: up to two
  /// lines of name, one of scientific name, one of chip.
  static double infoHeight(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle s) => scaler.scale(s.fontSize!) * (s.height ?? 1.3);
    return _padTop +
        line(_nameStyle) * 2 +
        1 +
        line(_latinStyle) +
        _chipGap +
        line(_chipStyle) +
        _padBottom +
        // Slack for the text engine's line-height rounding.
        4;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final badge = nextWaterBadge(plant, ref.watch(myPlantsTodayProvider));

    // CanopyCard paints its edge under the content, so a full-bleed photo
    // would cover it at the top and sides. Draw the same edge again on top.
    return CanopyCard(
      key: ValueKey('plant-${plant.uuid}'),
      padding: EdgeInsets.zero,
      radius: AppSpacing.rMd,
      onTap: () =>
          GoRouter.maybeOf(context)?.go('${AppRoutes.myPlants}/${plant.uuid}'),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppSpacing.rMd),
          border: Border.all(color: ext.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: photoAspect,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Hero(
                    tag: 'plant-photo-${plant.uuid}',
                    child: _photo(context, ext),
                  ),
                  if (badge != null)
                    Positioned(
                      left: AppSpacing.sm,
                      top: AppSpacing.sm,
                      child: _WaterBadge(badge: badge),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  _padX,
                  _padTop,
                  _padX,
                  _padBottom,
                ),
                child: Hero(
                  tag: 'plant-head-${plant.uuid}',
                  // A Hero flies outside the card's Material: keep the text
                  // styled in flight.
                  child: Material(
                    type: MaterialType.transparency,
                    child: _head(cs, ext),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _head(ColorScheme cs, GreenThumbExtension ext) {
    final latin = plant.scientificName.trim();
    final label = plant.health.label.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          plant.commonName.isEmpty ? latin : plant.commonName,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: _nameStyle.copyWith(color: cs.onSurface),
        ),
        if (latin.isNotEmpty && plant.commonName.isNotEmpty) ...[
          const SizedBox(height: 1),
          Text(
            latin,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _latinStyle.copyWith(color: ext.ink3),
          ),
        ],
        // The mirror's own label, or nothing: never an invented one.
        if (label.isNotEmpty) ...[
          const SizedBox(height: _chipGap),
          Row(
            key: healthChipKey,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: healthDotColor(plant.health.status, ext),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _chipStyle.copyWith(color: ext.ink2),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _photo(BuildContext context, GreenThumbExtension ext) {
    final url = plant.photoUrl;
    if (url == null) {
      return PlantAccentTile(
        uuid: plant.uuid,
        child: Positioned(
          right: AppSpacing.sm,
          bottom: AppSpacing.sm,
          child: _AddPhotoHint(uuid: plant.uuid),
        ),
      );
    }
    return ApiImage(
      url: url,
      fit: BoxFit.cover,
      placeholder: (_, _) => photoPlaceholder(context),
      errorWidget: (_, _, _) => photoPlaceholder(context),
    );
  }
}

/// The health dot: the ok, warn or late tone for the mirror's status.
Color healthDotColor(String status, GreenThumbExtension ext) =>
    switch (status) {
      'fair' => ext.statusWarn,
      'struggling' => ext.berry,
      _ => ext.statusOk,
    };

/// A photo still loading (or one that failed): the same quiet green field
/// on every card, with a faint leaf, so the slot still reads as the picture
/// and the names lead.
Widget photoPlaceholder(BuildContext context) {
  final ext = context.canopy;
  final dark = Theme.of(context).brightness == Brightness.dark;
  final base = dark ? ext.surface2 : ext.ground;
  return DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.alphaBlend(
            ext.leaf.withValues(alpha: dark ? 0.09 : 0.18),
            base,
          ),
          Color.alphaBlend(
            ext.leaf.withValues(alpha: dark ? 0.05 : 0.13),
            base,
          ),
        ],
      ),
    ),
    child: LayoutBuilder(
      builder: (context, box) => Center(
        child: Icon(
          LucideIcons.leaf,
          size: box.maxHeight * 0.2,
          color: ext.leaf.withValues(alpha: dark ? 0.3 : 0.45),
        ),
      ),
    ),
  );
}

/// The pale pill over a photo: the next-water badge and the "Add photo"
/// hint share it. The pill is always light (it sits on a photo or a light
/// accent tile), so its ink is the light theme's.
class _PhotoPill extends StatelessWidget {
  const _PhotoPill({required this.icon, required this.text, this.color});

  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ink = color ?? CanopyPalette.light.ink2;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: CanopyPalette.light.surface2.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: ink),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.meta.copyWith(
                fontSize: 11,
                height: 1.3,
                fontWeight: FontWeight.w600,
                color: ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WaterBadge extends StatelessWidget {
  const _WaterBadge({required this.badge});

  final ({String text, bool late, bool done}) badge;

  @override
  Widget build(BuildContext context) => _PhotoPill(
    icon: badge.done ? LucideIcons.check : LucideIcons.droplet,
    text: badge.text,
    color: badge.late ? CanopyPalette.light.berry : CanopyPalette.light.primary,
  );
}

/// "Add photo" on a card with no photo: opens the camera to re-scan this
/// plant, which gives it one.
class _AddPhotoHint extends StatelessWidget {
  const _AddPhotoHint({required this.uuid});

  final String uuid;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: GestureDetector(
      key: ValueKey('add-photo-$uuid'),
      behavior: HitTestBehavior.opaque,
      onTap: () => GoRouter.maybeOf(context)?.push(cameraRescanPath(uuid)),
      // A 44 pt target around the small pill; the pill keeps its place at
      // the bottom-right corner.
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: const Align(
          alignment: Alignment.bottomRight,
          widthFactor: 1,
          heightFactor: 1,
          child: Padding(
            padding: EdgeInsets.all(6),
            child: _PhotoPill(icon: LucideIcons.camera, text: 'Add photo'),
          ),
        ),
      ),
    ),
  );
}
