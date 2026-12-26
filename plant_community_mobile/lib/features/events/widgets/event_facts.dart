/// When and where, as the event page shows them. Every word arrives ready.
library;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import 'event_parts.dart';

/// The day, with its little calendar leaf, the hours, and how it repeats.
class EventDateFact extends StatelessWidget {
  const EventDateFact({
    super.key,
    required this.month,
    required this.dayOfMonth,
    required this.title,
    required this.time,
    this.repeat,
  });

  /// "Dec" and "26", on the leaf.
  final String month;
  final String dayOfMonth;

  /// "Saturday, December 26".
  final String title;
  final String time;
  final String? repeat;

  @override
  Widget build(BuildContext context) {
    final repeats = repeat;
    return MergeSemantics(
      child: _Fact(
        lead: _DateLeaf(month: month, dayOfMonth: dayOfMonth),
        title: title,
        lines: [time],
        under: repeats == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Line(
                  icon: LucideIcons.repeat,
                  text: repeats,
                  style: AppTypography.bodySm,
                ),
              ),
      ),
    );
  }
}

/// The venue and its address, or "Online" with the join link.
class EventPlaceFact extends StatelessWidget {
  const EventPlaceFact({
    super.key,
    required this.online,
    required this.title,
    this.lines = const [],
    this.linkText,
    this.onLink,
  });

  final bool online;
  final String title;
  final List<String> lines;

  /// Shown only with [onLink]; the whole fact is then pressed.
  final String? linkText;
  final VoidCallback? onLink;

  @override
  Widget build(BuildContext context) {
    final open = onLink;
    final link = open == null ? null : linkText;
    final fact = _Fact(
      lead: Icon(
        online ? LucideIcons.video : LucideIcons.mapPin,
        size: AppSpacing.iconMD,
        color: context.canopy.ink2,
      ),
      title: title,
      lines: lines,
      under: link == null
          ? null
          : Text(
              link,
              style: AppTypography.body.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
                fontWeight: FontWeight.w600,
                decoration: TextDecoration.underline,
              ),
            ),
    );
    if (link == null) return MergeSemantics(child: fact);
    return Semantics(
      container: true,
      link: true,
      label: [title, ...lines, link].join('\n'),
      onTap: open,
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.rSm),
        onTap: open,
        child: fact,
      ),
    );
  }
}

/// The host's note for this date.
class EventHostNote extends StatelessWidget {
  const EventHostNote(this.note, {super.key});

  final String note;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: context.canopy.statusWarn.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(AppSpacing.rSm),
    ),
    child: Text(
      note,
      style: AppTypography.body.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

class _Fact extends StatelessWidget {
  const _Fact({
    required this.lead,
    required this.title,
    required this.lines,
    this.under,
  });

  final Widget lead;
  final String title;
  final List<String> lines;
  final Widget? under;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 48,
          height: 48,
          clipBehavior: Clip.antiAlias,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: canopy.surface2,
            border: Border.all(color: canopy.line2),
            borderRadius: BorderRadius.circular(AppSpacing.rSm),
          ),
          child: lead,
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AppTypography.bodyLg.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              for (final line in lines)
                Text(
                  line,
                  style: AppTypography.body.copyWith(color: canopy.ink2),
                ),
              ?under,
            ],
          ),
        ),
      ],
    );
  }
}

/// Decorative: the line beside it says the date in full. It keeps one size,
/// being a picture of a date in a fixed box.
class _DateLeaf extends StatelessWidget {
  const _DateLeaf({required this.month, required this.dayOfMonth});

  final String month;
  final String dayOfMonth;

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    return ExcludeSemantics(
      child: MediaQuery.withNoTextScaling(
        child: Column(
          children: [
            Container(
              width: double.infinity,
              color: context.canopy.surface3,
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                month,
                textAlign: TextAlign.center,
                style: AppTypography.micro.copyWith(
                  color: ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(
              child: Center(
                child: Text(
                  dayOfMonth,
                  style: AppTypography.lead.copyWith(
                    color: ink,
                    fontWeight: FontWeight.w600,
                    height: 1,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
