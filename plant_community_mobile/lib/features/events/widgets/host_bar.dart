/// What whoever may change an event sees above it: that it is theirs to run,
/// what became of the last thing they did, and the ways to edit it, cancel it
/// and put it back on. Ported from web/src/components/events/HostBar.tsx.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/clay_button.dart';
import '../models/event.dart';
import '../providers/host_actions.dart';
import '../utils/event_dates.dart';
import '../utils/event_errors.dart' show HostAct;
import '../utils/event_rows.dart';
import '../utils/events_clock.dart';
import '../utils/host_text.dart';
import '../utils/viewer_zone.dart';
import 'edit_date_sheet.dart';
import 'event_parts.dart';
import 'host_sheets.dart';

class HostBar extends ConsumerWidget {
  const HostBar({
    super.key,
    required this.event,
    required this.actions,
    required this.row,
    required this.over,
    required this.isHost,
    this.said,
  });

  final EventDetail event;

  /// The page's own.
  final HostActionsProvider actions;

  /// The date on the page.
  final EventDateRow? row;

  /// It has ended, so nothing about it can change.
  final bool over;

  /// Not staff looking after someone else's event.
  final bool isHost;

  /// What became of the last action.
  final String? said;

  /// The date that can be changed on its own, if there is one.
  EventDateRow? get _oneOfSeveral => event.repeat != null && !over ? row : null;

  void _ask(
    BuildContext context,
    WidgetRef ref,
    HostAct act, [
    EventDateRow? row,
  ]) => askHostAction(
    context,
    ref,
    actions: actions,
    event: event,
    action: (act: act, row: row),
    shown: this.row,
    isHost: isHost,
  );

  String _only(WidgetRef ref, EventDateRow row) {
    final day = dayText(
      row,
      event,
      DayStyle.short,
      viewerZone: ref.read(viewerZoneProvider).value,
      now: ref.read(eventsClockProvider)(),
    );
    return 'Only $day';
  }

  HostActions _actions(WidgetRef ref) => ref.read(actions.notifier);

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final row = _oneOfSeveral;
    var part = EventPart.all;
    if (row != null) {
      _actions(ref).clear();
      final isOff = event.status == EventStatus.cancelled;
      final isTimed = canRetime(event, row, ref.read(eventsClockProvider)());
      final picked = await showPartSheet(
        context,
        title: 'What do you want to change?',
        date: (
          title: _only(ref, row),
          hint: isTimed ? 'Its time, or a short note' : 'A short note',
        ),
        all: isOff
            ? (title: 'The whole event', hint: 'Its details and photo')
            : (
                title: 'All upcoming dates',
                hint: 'Anything, including the place and the schedule',
              ),
      );
      if (picked == null || !context.mounted) return;
      part = picked;
    }
    if (part == EventPart.date && row != null) {
      await showEditDateSheet(context, _actions(ref), event: event, row: row);
    } else {
      await context.push(editEventPath(event.slug));
    }
  }

  Future<void> _cancel(BuildContext context, WidgetRef ref) async {
    final row = _oneOfSeveral;
    if (row == null || row.cancelled) {
      return _ask(context, ref, HostAct.cancel);
    }
    _actions(ref).clear();
    final part = await showPartSheet(
      context,
      title: 'What do you want to cancel?',
      date: (
        title: _only(ref, row),
        hint: 'Anyone attending is told. ${othersText(event)}',
      ),
      all: (title: 'The whole event', hint: cancelHint(event, isHost: isHost)),
    );
    if (part == null || !context.mounted) return;
    _ask(context, ref, HostAct.cancel, part == EventPart.date ? row : null);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget button(
      String label,
      ClayButtonVariant variant,
      VoidCallback onPressed,
    ) => ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: ClayButton(
        label: label,
        variant: variant,
        size: ClayButtonSize.medium,
        fullWidth: true,
        wrap: true,
        onPressed: onPressed,
      ),
    );
    final edit = button(
      'Edit',
      ClayButtonVariant.secondary,
      () => _edit(context, ref),
    );
    final canCancel = event.cancelScope != null;
    return HostBox(
      title: isHost ? 'You’re hosting this event' : null,
      said: said,
      child: canCancel || event.canRestore
          ? Pair(
              need: 290,
              first: edit,
              second: button(
                canCancel ? 'Cancel event' : 'Put it back on',
                ClayButtonVariant.outline,
                canCancel
                    ? () => _cancel(context, ref)
                    : () => _ask(context, ref, HostAct.restore),
              ),
            )
          : edit,
    );
  }
}

/// The box above an event for whoever runs it, or did until just now: then
/// there is only [said].
class HostBox extends StatelessWidget {
  const HostBox({super.key, this.title, this.said, this.child});

  final String? title;
  final String? said;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      decoration: BoxDecoration(
        color: canopy.surface3,
        border: Border.all(color: canopy.line2),
        borderRadius: BorderRadius.circular(AppSpacing.rMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title case final title?)
            Text(
              title,
              style: AppTypography.bodyLg.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
          // The page announces it.
          if (said case final said?)
            Text(said, style: AppTypography.body.copyWith(color: canopy.ink2)),
          if (child case final child?) ...[
            if (title != null || said != null) const SizedBox(height: 10),
            child,
          ],
        ],
      ),
    );
  }
}
