import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../my_plants/data/my_plants_view.dart';
import '../../my_plants/widgets/plant_tile.dart';
import 'home_section_heading.dart';

/// "This week": the next few care tasks, one row each.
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
        SizedBox(height: ext.gapY / 2),
        for (final (i, row) in rows.indexed) ...[
          if (i > 0) Divider(height: 1, thickness: 1, color: ext.line),
          _WeekRow(row: row),
        ],
      ],
    );
  }
}

class _WeekRow extends StatelessWidget {
  const _WeekRow({required this.row});

  final DueCare row;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final due = row.task.scheduledDate.toLocal();
    final watering = row.task.taskType == 'watering';
    return InkWell(
      key: ValueKey('week-${row.plant.uuid}-${row.task.taskType}'),
      onTap: () => context.push(myPlantPath(row.plant.uuid)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox.square(
                dimension: 48,
                child: PlantPhoto(plant: row.plant),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    PlantTile.nameOf(row.plant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.uiLabel.copyWith(color: cs.onSurface),
                  ),
                  Text(
                    watering ? 'Water' : 'Feed',
                    maxLines: 1,
                    style: AppTypography.bodySm.copyWith(color: ext.ink2),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(
              DateFormat('EEE d').format(due).toUpperCase(),
              maxLines: 1,
              style: AppTypography.label.copyWith(color: ext.ink2),
            ),
          ],
        ),
      ),
    );
  }
}
