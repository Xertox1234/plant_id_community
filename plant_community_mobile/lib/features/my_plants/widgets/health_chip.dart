import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../models/my_plant.dart';

/// The colour of a health status: well (thriving, healthy), wants a look
/// (fair, diseased, pest damage) or bad (struggling, dying, dead).
Color healthColorOf(String status, GreenThumbExtension ext) => switch (status) {
  'thriving' || 'healthy' => ext.statusOk,
  'fair' || 'diseased' || 'pest_damage' => ext.statusWarn,
  'struggling' || 'dying' || 'dead' => ext.berry,
  _ => ext.ink3,
};

IconData _iconOf(String status) => switch (status) {
  'thriving' || 'healthy' => LucideIcons.heart,
  'struggling' || 'dying' || 'dead' => LucideIcons.triangleAlert,
  _ => LucideIcons.circleAlert,
};

/// "⚠ Needs attention · scan Dec 3": the plant's health and where it came
/// from. Tapping it lets the owner set the health by hand.
class HealthChip extends StatelessWidget {
  const HealthChip({super.key, required this.health, required this.onTap});

  final MyPlantHealth health;
  final VoidCallback onTap;

  /// The chip's full tap target, at least 44 pt tall.
  static const tapTargetKey = ValueKey('health-chip-target');

  /// "· scan Dec 3", "· set by you", or null for the default health.
  static String? sourceOf(MyPlantHealth h) {
    if (h.source == 'manual') return '· set by you';
    final at = h.updatedAt;
    if (h.source == 'scan' && at != null) {
      return '· scan ${DateFormat('MMM d').format(at.toLocal())}';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final color = healthColorOf(health.status, ext);
    final label = health.label.isEmpty ? 'Unknown' : health.label;
    final source = sourceOf(health);
    final radius = BorderRadius.circular(17);
    return Semantics(
      button: true,
      label: [
        'Health: $label',
        if (source != null) source.substring(2),
        'Set health',
      ].join(', '),
      onTap: onTap,
      excludeSemantics: true,
      // The chip is drawn about 34 pt tall, as in the mockup; the detector
      // makes the whole 44 pt row around it a target too (the ripple stays
      // on the chip, whose own InkWell wins a tap inside it).
      child: GestureDetector(
        key: tapTargetKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            widthFactor: 1,
            child: Material(
              color: color.withValues(alpha: 0.14),
              shape: RoundedRectangleBorder(
                borderRadius: radius,
                side: BorderSide(color: color.withValues(alpha: 0.30)),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onTap,
                splashColor: color.withValues(alpha: 0.12),
                highlightColor: color.withValues(alpha: 0.10),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 12, 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(_iconOf(health.status), size: 14, color: color),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text.rich(
                          TextSpan(
                            text: label,
                            children: [
                              if (source != null)
                                TextSpan(
                                  text: ' ',
                                  children: [
                                    TextSpan(
                                      text: source,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w500,
                                        color: color.withValues(alpha: 0.8),
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                          style: AppTypography.body.copyWith(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: color,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(LucideIcons.chevronDown, size: 14, color: color),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
