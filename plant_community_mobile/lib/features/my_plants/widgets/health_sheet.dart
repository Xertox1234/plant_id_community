import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../my_plants_constants.dart';
import 'health_chip.dart';

/// The bottom sheet behind the health chip: the four statuses the owner can
/// set by hand, the current one checked.
class HealthSheet extends StatelessWidget {
  const HealthSheet({super.key, required this.current});

  final String current;

  /// Shows the sheet; completes with the chosen status (one of
  /// [handHealthLabels]' keys), or null when it was closed without a choice.
  static Future<String?> show(BuildContext context, String current) =>
      showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => HealthSheet(current: current),
      );

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        ext.padScreen,
        0,
        ext.padScreen,
        AppSpacing.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'How is it doing?',
              style: AppTypography.h3.copyWith(color: cs.onSurface),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Your choice replaces the last scan until the next one.',
            style: AppTypography.bodySm.copyWith(color: ext.ink2),
          ),
          const SizedBox(height: AppSpacing.md),
          for (final entry in handHealthLabels.entries)
            _Option(
              status: entry.key,
              label: entry.value,
              selected: entry.key == current,
              onTap: () => Navigator.of(context).pop(entry.key),
            ),
        ],
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({
    required this.status,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String status;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final color = healthColorOf(status, ext);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: selected ? ext.surface2 : Colors.transparent,
        borderRadius: BorderRadius.circular(AppSpacing.rTileMd),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppSpacing.rTileMd),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm + 4,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      label,
                      style: AppTypography.body.copyWith(
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                  if (selected)
                    Icon(LucideIcons.check, size: 18, color: cs.primary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
