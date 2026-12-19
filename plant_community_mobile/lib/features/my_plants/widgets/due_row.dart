import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../models/my_plant.dart';
import 'plant_tile.dart' show PlantPhoto;

/// One task in "Needs care today": the plant's thumbnail, its name, "Water ·
/// due today" (or "· 1 day late", in berry), and a one-tap "Watered" /
/// "Fed" button.
class DueRow extends StatelessWidget {
  const DueRow({
    super.key,
    required this.plant,
    required this.task,
    required this.onDone,
    this.now,
  });

  final MyPlant plant;
  final NextTask task;
  final VoidCallback onDone;

  /// The clock for the due copy; defaults to [DateTime.now].
  final DateTime Function()? now;

  static Key doneKeyFor(String plantUuid, String taskType) =>
      ValueKey('due-done-$plantUuid-$taskType');

  bool get _watering => task.taskType == 'watering';

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final days = daysUntil(task.scheduledDate, (now ?? DateTime.now)());
    final what = _watering ? 'Water' : 'Fertilize';
    final when = days == 0
        ? 'due today'
        : dueLabel(task.scheduledDate, (now ?? DateTime.now)());
    final late = days < 0;
    final doneLabel = _watering ? 'Watered' : 'Fed';
    final name = plant.commonName.trim().isEmpty
        ? plant.scientificName
        : plant.commonName;

    return Container(
      padding: const EdgeInsets.fromLTRB(9, 9, 10, 9),
      decoration: BoxDecoration(
        color: ext.surface2,
        borderRadius: BorderRadius.circular(AppSpacing.rMd),
        border: Border.all(color: ext.line),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(AppSpacing.rTileSm),
            child: SizedBox.square(
              dimension: 40,
              child: ExcludeSemantics(child: PlantPhoto(plant: plant)),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.body.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    height: 1.2,
                    color: cs.onSurface,
                  ),
                ),
                Text(
                  '$what · $when',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.meta.copyWith(
                    fontSize: 12.5,
                    color: late ? ext.berry : ext.ink3,
                    fontWeight: late ? FontWeight.w500 : null,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Semantics(
            button: true,
            label: '$doneLabel: $name',
            onTap: onDone,
            excludeSemantics: true,
            child: OutlinedButton.icon(
              key: doneKeyFor(plant.uuid, task.taskType),
              onPressed: onDone,
              icon: Icon(LucideIcons.check, size: 15, color: cs.primary),
              label: Text(doneLabel),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 44),
                tapTargetSize: MaterialTapTargetSize.padded,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                foregroundColor: cs.primary,
                backgroundColor: ext.surface2,
                side: BorderSide(color: ext.line2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppSpacing.rTileSm),
                ),
                textStyle: AppTypography.body.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
