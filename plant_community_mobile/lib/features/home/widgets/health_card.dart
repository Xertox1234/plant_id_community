import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../my_plants/models/my_plant.dart';
import '../../my_plants/widgets/health_chip.dart';
import '../../my_plants/widgets/plant_tile.dart';
import '../home_motion.dart';
import 'home_section_heading.dart';

/// "Needs a look": the plant whose health most wants attention, with a way
/// to check it again. [others] more plants qualify.
class HealthCard extends StatelessWidget {
  const HealthCard({super.key, required this.plant, required this.others});

  final MyPlant plant;
  final int others;

  static const summaryKey = Key('home-health-summary');

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final health = plant.health;
    final name = PlantTile.nameOf(plant);
    final summary = health.summary.trim();
    final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.25;
    final summaryText = Padding(
      key: summaryKey,
      padding: EdgeInsets.only(top: largeText ? 10 : 6),
      child: Text(
        summary,
        maxLines: largeText ? 6 : 4,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.bodySm.copyWith(color: ext.ink2),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const HomeSectionHeading('Needs a look'),
        SizedBox(height: ext.gapY),
        DecoratedBox(
          decoration: BoxDecoration(
            color: homeCard(context),
            borderRadius: BorderRadius.circular(homeRadiusLg),
            border: Border.all(color: homeLine(context)),
            boxShadow: homeShadow(context),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: SizedBox.square(
                        dimension: 84,
                        child: PlantPhoto(
                          plant: plant,
                          quiet: true,
                          speciesArt: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.h3.copyWith(
                              color: cs.onSurface,
                            ),
                          ),
                          if (health.label.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              // A tinted chip in the status colour: a bare
                              // dot was too quiet for "Diseased".
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: healthColorOf(
                                    health.status,
                                    ext,
                                  ).withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 3,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: healthColorOf(
                                            health.status,
                                            ext,
                                          ),
                                          shape: BoxShape.circle,
                                        ),
                                        child: const SizedBox.square(
                                          dimension: 8,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          health.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTypography.uiLabel.copyWith(
                                            color: cs.onSurface,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          if (summary.isNotEmpty && !largeText) summaryText,
                        ],
                      ),
                    ),
                  ],
                ),
                // At large text the summary runs the card's full width.
                if (summary.isNotEmpty && largeText) summaryText,
                const SizedBox(height: 14),
                if (plant.pendingRescans.isEmpty)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      shape: const StadiumBorder(),
                      side: BorderSide(
                        color: cs.primary.withValues(alpha: 0.45),
                      ),
                    ),
                    onPressed: () => context.push(
                      '${AppRoutes.camera}?mode=diagnose&plant=${plant.uuid}',
                    ),
                    icon: Icon(
                      LucideIcons.camera,
                      size: homeIconSize(context, 18),
                    ),
                    label: const Text('Re-check with a photo'),
                  )
                else
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(LucideIcons.loader, size: 16, color: ext.ink2),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'Re-check in progress',
                          style: AppTypography.uiLabel.copyWith(
                            color: ext.ink2,
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        if (others > 0)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
              onPressed: () => context.go(AppRoutes.myPlants),
              child: Text('and $others more'),
            ),
          ),
      ],
    );
  }
}
