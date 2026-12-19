import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';

/// "− 7 days +": an interval in days, one day a tap, held to [min]..[max].
/// With [allowZero], one step below [min] is 0 ("Off") and one step up from
/// 0 is [min] again. With [unset], nothing is saved yet: it reads "Not
/// set" and either button sets [value], the suggested start.
///
/// The value changes in place with no travel: it is tapped many times in a
/// row, so only the number and a selection tick move.
class IntervalStepper extends StatelessWidget {
  const IntervalStepper({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    this.allowZero = false,
    this.unset = false,
    required this.onChanged,
    this.semanticLabel = 'interval',
  });

  final int value;
  final int min;
  final int max;
  final bool allowZero;

  /// No interval saved yet: shows "Not set", and a tap on either button
  /// sets [value] rather than stepping away from it.
  final bool unset;
  final ValueChanged<int> onChanged;

  /// What the buttons change, for screen readers: "Decrease [semanticLabel]".
  final String semanticLabel;

  static const decreaseKey = ValueKey('interval-stepper-decrease');
  static const increaseKey = ValueKey('interval-stepper-increase');

  /// "Off", "1 day" or "N days".
  static String labelOf(int days) => days == 0
      ? 'Off'
      : days == 1
      ? '1 day'
      : '$days days';

  int? get _down {
    if (unset) return value;
    if (value == 0) return null;
    if (value <= min) return allowZero ? 0 : null;
    return value - 1;
  }

  int? get _up {
    if (unset) return value;
    if (value == 0 && allowZero) return min;
    if (value >= max) return null;
    return value + 1;
  }

  void _step(int? to) {
    if (to == null) return;
    HapticFeedback.selectionClick();
    onChanged(to);
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final down = _down;
    final up = _up;
    final label = unset ? 'Not set' : labelOf(value);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: ext.line2),
        borderRadius: BorderRadius.circular(AppSpacing.rSm + 2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepButton(
            key: decreaseKey,
            icon: LucideIcons.minus,
            tooltip: 'Decrease $semanticLabel',
            onPressed: down == null ? null : () => _step(down),
          ),
          Container(
            constraints: const BoxConstraints(minWidth: 64, minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border.symmetric(vertical: BorderSide(color: ext.line)),
            ),
            child: Semantics(
              liveRegion: true,
              label: '$semanticLabel: $label',
              excludeSemantics: true,
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: AppTypography.body.copyWith(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: value == 0 || unset ? ext.ink3 : cs.onSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          _StepButton(
            key: increaseKey,
            icon: LucideIcons.plus,
            tooltip: 'Increase $semanticLabel',
            onPressed: up == null ? null : () => _step(up),
          ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(icon, size: 16),
    color: Theme.of(context).colorScheme.primary,
    disabledColor: context.canopy.ink3.withValues(alpha: 0.45),
    constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(
      shape: const RoundedRectangleBorder(),
      tapTargetSize: MaterialTapTargetSize.padded,
    ),
  );
}
