import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../my_plants/data/my_plants_view.dart';
import '../../my_plants/widgets/log_care.dart';
import '../../my_plants/widgets/plant_tile.dart';
import '../home_motion.dart';
import 'home_section_heading.dart';

/// "This week": the next few care tasks, one row each, on one card. A row
/// opens the plant; its button logs the care early.
class WeekList extends StatelessWidget {
  const WeekList({super.key, required this.rows});

  final List<DueCare> rows;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final ext = context.canopy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const HomeSectionHeading('This week'),
        SizedBox(height: ext.gapY),
        HomeRaised(
          radius: homeRadiusLg,
          child: Material(
            color: homeCard(context),
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(homeRadiusLg),
              side: BorderSide(color: homeLine(context)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, row) in rows.indexed) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      thickness: 1,
                      indent: 14,
                      endIndent: 14,
                      color: homeLine(context),
                    ),
                  _WeekRow(row: row),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _WeekRow extends ConsumerWidget {
  const _WeekRow({required this.row});

  final DueCare row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final due = row.task.scheduledDate.toLocal();
    final watering = row.task.taskType == 'watering';
    final name = PlantTile.nameOf(row.plant);
    final id = '${row.plant.uuid}-${row.task.taskType}';
    return InkWell(
      key: ValueKey('week-$id'),
      onTap: () => context.push(myPlantPath(row.plant.uuid)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox.square(
                dimension: 48,
                child: PlantPhoto(
                  plant: row.plant,
                  quiet: true,
                  speciesArt: true,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.uiLabel.copyWith(color: cs.onSurface),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    DateFormat('EEE d').format(due).toUpperCase(),
                    maxLines: 1,
                    style: AppTypography.label.copyWith(color: ext.ink2),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            // Names the care it logs: a ring, a tick and "Done" each read
            // as a state, not an action.
            Tooltip(
              message: '${watering ? 'Log watering' : 'Log feeding'} for $name',
              child: OutlinedButton.icon(
                key: ValueKey('week-log-$id'),
                style: OutlinedButton.styleFrom(
                  // 36 tall to the eye; the padded tap target keeps 48.
                  // One width for Water and Feed, so the pills line up.
                  minimumSize: const Size(88, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  shape: const StadiumBorder(),
                  side: BorderSide(color: cs.primary.withValues(alpha: 0.45)),
                  textStyle: AppTypography.buttonSm,
                ),
                onPressed: () => logDueCare(context, ref, row),
                icon: Icon(
                  watering ? LucideIcons.droplet : LucideIcons.sprout,
                  size: homeIconSize(context, 15),
                  color: cs.tertiary,
                ),
                // Short on purpose: "Water early" overflows at 375 pt with 1.5x
                // text.
                label: Text(watering ? 'Water' : 'Feed'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
