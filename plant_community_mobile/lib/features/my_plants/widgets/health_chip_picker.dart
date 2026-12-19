import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../models/my_plant.dart';
import 'plant_grid_card.dart' show healthDotColor;

/// The four statuses a person can hand-pick, in the sheet's order, with the
/// label the server gives each (`HEALTH_LABELS_MY_PLANTS`).
const healthChoices = <(String, String)>[
  ('thriving', 'Thriving'),
  ('healthy', 'Healthy'),
  ('fair', 'Needs attention'),
  ('struggling', 'Struggling'),
];

/// The label for [status] from [healthChoices], or null.
String? healthLabelFor(String status) =>
    healthChoices.where((c) => c.$1 == status).firstOrNull?.$2;

/// "· scan Dec 3" or "· set by you Dec 3" after the chip; null when the
/// health has no source or date worth naming.
String? healthSourceText(PlantHealth health) {
  final at = health.updatedAt;
  if (at == null) return null;
  final day = DateFormat('MMM d').format(at.toLocal());
  return switch (health.source) {
    'scan' => '· scan $day',
    'manual' => '· set by you $day',
    _ => null,
  };
}

/// The plant page's health chip (mockup frame 2): a tinted pill with the
/// mirror's label. With no label it reads "Set health" in neutral ink, never
/// an invented status. A 44 pt target around the 36 pt pill.
class HealthChip extends StatelessWidget {
  const HealthChip({super.key, required this.health, required this.onTap});

  final PlantHealth health;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final label = health.label.trim();
    final unset = label.isEmpty;
    final tone = unset ? ext.ink2 : healthDotColor(health.status, ext);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fill = unset
        ? ext.surface2
        : Color.alphaBlend(
            tone.withValues(alpha: dark ? 0.22 : 0.16),
            ext.surface2,
          );
    final ink = unset ? ext.ink2 : (dark ? cs.onSurface : tone);
    return Semantics(
      button: true,
      label: unset ? 'Set health' : 'Health: $label. Change',
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            customBorder: const StadiumBorder(),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Container(
                constraints: const BoxConstraints(minHeight: 36),
                padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
                decoration: ShapeDecoration(
                  color: fill,
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: unset ? ext.line2 : tone.withValues(alpha: 0.35),
                    ),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      unset
                          ? LucideIcons.heartPulse
                          : health.status == 'fair' ||
                                health.status == 'struggling'
                          ? LucideIcons.triangleAlert
                          : LucideIcons.heart,
                      size: 14,
                      color: ink,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(
                      child: Text(
                        unset ? 'Set health' : label,
                        style: AppTypography.meta.copyWith(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: ink,
                        ),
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

/// The hand-pick sheet: the four statuses, the current one marked. Returns
/// the picked status, or null when dismissed. Each row is a 48 pt target.
Future<String?> showHealthPicker(BuildContext context, {String? current}) =>
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final ext = context.canopy;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  0,
                  AppSpacing.lg,
                  AppSpacing.sm,
                ),
                child: Text('How is it doing?', style: AppTypography.h3),
              ),
              for (final (status, label) in healthChoices)
                ListTile(
                  minTileHeight: 52,
                  leading: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: healthDotColor(status, ext),
                    ),
                  ),
                  title: Text(label),
                  trailing: status == current
                      ? const Icon(LucideIcons.check, size: 18)
                      : null,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.of(context).pop(status);
                  },
                ),
              const SizedBox(height: AppSpacing.sm),
            ],
          ),
        );
      },
    );
