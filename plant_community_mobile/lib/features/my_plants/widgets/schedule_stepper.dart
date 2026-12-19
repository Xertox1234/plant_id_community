import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';

/// "Off" for 0, "1 day", "N days"; "—" when nothing is set yet.
String scheduleDaysText(int? days) => switch (days) {
  null => '—',
  0 => 'Off',
  1 => '1 day',
  _ => '$days days',
};

/// The Schedule row's − value + control (mockup frame 2). Each button is a
/// 44 pt target; a press ticks [HapticFeedback.selectionClick]; at a limit
/// the button is disabled rather than silently doing nothing. Keys:
/// `<keyPrefix>-minus` and `<keyPrefix>-plus`.
class ScheduleStepper extends StatelessWidget {
  const ScheduleStepper({
    super.key,
    required this.keyPrefix,
    required this.label,
    required this.value,
    required this.start,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String keyPrefix;

  /// For screen readers: "Water every".
  final String label;

  /// The shown value; null when not set (the first press starts at [start]).
  final int? value;
  final int start;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final v = value;
    final canDown = v == null || v > min;
    final canUp = v == null || v < max;

    Widget button(String side, IconData icon, bool enabled, int next) =>
        Semantics(
          button: true,
          enabled: enabled,
          label: side == 'minus' ? '$label, fewer days' : '$label, more days',
          excludeSemantics: true,
          child: SizedBox(
            width: 44,
            height: 44,
            child: InkWell(
              key: ValueKey('$keyPrefix-$side'),
              onTap: enabled
                  ? () {
                      HapticFeedback.selectionClick();
                      onChanged(next);
                    }
                  : null,
              child: Icon(
                icon,
                size: 18,
                color: enabled ? cs.primary : ext.ink3.withValues(alpha: 0.4),
              ),
            ),
          ),
        );

    return Material(
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: ext.line2),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          button(
            'minus',
            LucideIcons.minus,
            canDown,
            v == null ? start : v - 1,
          ),
          Container(
            constraints: const BoxConstraints(minWidth: 64, minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              border: Border.symmetric(vertical: BorderSide(color: ext.line)),
            ),
            child: Semantics(
              liveRegion: true,
              label: '$label ${scheduleDaysText(v)}',
              excludeSemantics: true,
              child: Text(
                scheduleDaysText(v),
                style: AppTypography.uiLabel.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          button('plus', LucideIcons.plus, canUp, v == null ? start : v + 1),
        ],
      ),
    );
  }
}
