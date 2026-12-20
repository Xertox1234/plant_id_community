import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/canopy_palette.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../my_plants/data/my_plants_view.dart';
import '../../my_plants/models/my_plant.dart' show dueLabel;
import '../../my_plants/widgets/log_care.dart';
import '../../my_plants/widgets/plant_tile.dart';
import '../home_motion.dart';

/// Home's hero on a day with nothing due: the plant whose care comes next,
/// with its photo and a way to log that care early. A plant without a photo
/// gets a way to take one in the photo's place.
class NextUpCard extends ConsumerWidget {
  const NextUpCard({super.key, required this.next, required this.now});

  final DueCare next;
  final DateTime now;

  static const chipKey = Key('home-next-chip');
  static const logKey = Key('home-next-log');
  static const takePhotoKey = Key('home-next-take-photo');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final plant = next.plant;
    final watering = next.task.taskType == 'watering';
    final name = PlantTile.nameOf(plant);
    final latin = plant.scientificName.trim();
    final days = watering
        ? plant.care.wateringDays
        : plant.care.fertilizingDays;
    final when = dueLabel(next.task.scheduledDate, now);
    final hasPhoto = (plant.photoUrl ?? '').trim().isNotEmpty;
    void open() => context.push(myPlantPath(plant.uuid));

    final chip = _Chip(label: 'Next up · ${when.toLowerCase()}');
    return Material(
      key: ValueKey('next-${plant.uuid}-${next.task.taskType}'),
      color: ext.surface2,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(homeRadiusXl),
        side: BorderSide(color: ext.line),
      ),
      child: InkWell(
        onTap: open,
        excludeFromSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasPhoto)
              AspectRatio(
                aspectRatio: 16 / 10,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ExcludeSemantics(child: PlantPhoto(plant: plant)),
                    Positioned(left: 14, top: 14, child: chip),
                  ],
                ),
              )
            else
              _NoPhotoPanel(
                tone: PlantPhoto.toneOf(plant.uuid),
                chip: chip,
                onCheck: plant.pendingRescans.isNotEmpty
                    ? null
                    : () => context.push(
                        '${AppRoutes.camera}?mode=diagnose'
                        '&plant=${plant.uuid}',
                      ),
              ),
            Semantics(
              button: true,
              label:
                  '$name, ${watering ? 'watering' : 'feeding'} '
                  '${when.toLowerCase()}',
              onTap: open,
              excludeSemantics: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.h2.copyWith(color: cs.onSurface),
                    ),
                    if (latin.isNotEmpty && latin != name)
                      Text(
                        latin,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodySm.copyWith(
                          color: ext.ink2,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    if (!hasPhoto)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          plant.pendingRescans.isEmpty
                              ? 'No photo yet. Keep a health check and its '
                                    'photo shows here.'
                              : 'Health check in progress.',
                          style: AppTypography.bodySm.copyWith(color: ext.ink2),
                        ),
                      ),
                    if (days != null && days > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '${watering ? 'Water' : 'Feed'} '
                          '${days == 1 ? 'every day' : 'every $days days'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.meta.copyWith(color: ext.ink3),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
              // Outlined, not filled: nothing is due, this is the early
              // option. The due cards keep the filled button.
              child: OutlinedButton.icon(
                key: logKey,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  shape: const StadiumBorder(),
                  textStyle: AppTypography.button,
                ),
                onPressed: () => logDueCare(context, ref, next),
                icon: Icon(
                  watering ? LucideIcons.droplet : LucideIcons.sprout,
                  size: 18,
                ),
                label: Text(watering ? 'Water early' : 'Feed early'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Where the photo would be: a quiet panel in the plant's own tone, with
/// the way to get a photo. Its height follows its contents, so large text
/// grows it instead of clipping.
class _NoPhotoPanel extends StatelessWidget {
  const _NoPhotoPanel({
    required this.tone,
    required this.chip,
    required this.onCheck,
  });

  final CanopyTileTone tone;
  final Widget chip;

  /// Null while a check of this plant is already running.
  final VoidCallback? onCheck;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // The tile tones are light-mode pastels; on dark they glare, so they
    // only tint the surface there.
    final fill = Color.alphaBlend(
      tone.colors.last.withValues(alpha: dark ? 0.16 : 0.5),
      ext.surface3,
    );
    return ColoredBox(
      color: fill,
      child: Stack(
        children: [
          Positioned(
            right: -22,
            bottom: -34,
            child: ExcludeSemantics(
              child: Icon(
                LucideIcons.leaf,
                size: 168,
                color: cs.onSurface.withValues(alpha: dark ? 0.1 : 0.12),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                chip,
                const SizedBox(height: 28),
                if (onCheck != null)
                  FilledButton.icon(
                    key: NextUpCard.takePhotoKey,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(44, 44),
                      shape: const StadiumBorder(),
                      textStyle: AppTypography.buttonSm,
                    ),
                    onPressed: onCheck,
                    icon: const Icon(LucideIcons.camera, size: 18),
                    label: const Text('Check it with a photo'),
                  )
                else
                  const SizedBox(height: 44),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "Next up · tomorrow": quieter than the due chip, which is on clay.
class _Chip extends StatelessWidget {
  const _Chip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      key: NextUpCard.chipKey,
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: context.canopy.line),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          label,
          maxLines: 1,
          style: AppTypography.uiLabel.copyWith(color: cs.onSurface),
        ),
      ),
    );
  }
}
