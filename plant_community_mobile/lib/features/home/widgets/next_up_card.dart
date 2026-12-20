import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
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
            AspectRatio(
              aspectRatio: 16 / 10,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // With no photo this is the plant's own colour and leaf.
                  ExcludeSemantics(
                    child: PlantPhoto(plant: plant, iconScale: 0.3),
                  ),
                  Positioned(left: 14, top: 14, child: chip),
                  if (!hasPhoto && plant.pendingRescans.isEmpty)
                    Positioned(
                      right: 14,
                      bottom: 14,
                      child: FilledButton.icon(
                        key: takePhotoKey,
                        style: FilledButton.styleFrom(
                          backgroundColor: cs.surface,
                          foregroundColor: cs.onSurface,
                          minimumSize: const Size(44, 44),
                          shape: const StadiumBorder(),
                          textStyle: AppTypography.buttonSm,
                        ),
                        onPressed: () => context.push(
                          '${AppRoutes.camera}?mode=diagnose'
                          '&plant=${plant.uuid}',
                        ),
                        icon: const Icon(LucideIcons.camera, size: 18),
                        label: const Text('Check it with a photo'),
                      ),
                    ),
                ],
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
                              ? 'No photo yet. A health check you keep '
                                    'becomes its picture.'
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
              child: FilledButton.tonalIcon(
                key: logKey,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  shape: const StadiumBorder(),
                  textStyle: AppTypography.button,
                ),
                onPressed: () => logDueCare(context, ref, next),
                icon: Icon(
                  watering ? LucideIcons.droplet : LucideIcons.sprout,
                  size: 18,
                ),
                label: Text(watering ? 'Watered' : 'Fed'),
              ),
            ),
          ],
        ),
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
