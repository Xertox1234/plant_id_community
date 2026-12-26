/// The questions the host is asked before anything of an event changes. Ported
/// from web/src/components/events/ChoiceDialog.tsx and HostActionDialog.tsx.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../forum/providers/forum_providers.dart' show forumViewerProvider;
import '../models/event.dart';
import '../providers/events_providers.dart';
import '../providers/host_actions.dart';
import '../services/events_api.dart';
import '../utils/event_dates.dart';
import '../utils/event_errors.dart' show HostAct;
import '../utils/events_clock.dart';
import '../utils/host_text.dart';
import '../utils/viewer_zone.dart';
import 'event_sheets.dart';

/// Closes the sheet of [context]. Once it is closing this does nothing: a pop
/// would take the page under it. A page can have opened above it, and stays.
void closeSheet<T>(BuildContext context, [T? result]) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  final navigator = Navigator.of(context);
  route.isCurrent
      ? navigator.pop(result)
      : navigator.removeRoute(route, result);
}

/// How much of a repeating event is meant: the date on the page, or all of it.
enum EventPart { date, all }

typedef PartText = ({String title, String hint});

/// Null when it was closed without going on.
Future<EventPart?> showPartSheet(
  BuildContext context, {
  required String title,
  required PartText date,
  required PartText all,
}) => showEventSheet(
  context,
  builder: (_) => _PartSheet(title: title, date: date, all: all),
);

class _PartSheet extends ConsumerStatefulWidget {
  const _PartSheet({
    required this.title,
    required this.date,
    required this.all,
  });

  final String title;
  final PartText date;
  final PartText all;

  @override
  ConsumerState<_PartSheet> createState() => _PartSheetState();
}

class _PartSheetState extends ConsumerState<_PartSheet> {
  EventPart _part = EventPart.date;

  @override
  Widget build(BuildContext context) {
    // It was opened by someone else.
    ref.listen(forumViewerProvider, (_, _) => closeSheet<void>(context));
    Widget choice(EventPart part, PartText text) => PickRow(
      title: text.title,
      subtitle: text.hint,
      selected: _part == part,
      onTap: () => setState(() => _part = part),
    );
    return EventSheet(
      title: widget.title,
      confirm: 'Continue',
      back: 'Back',
      onConfirm: () => closeSheet(context, _part),
      children: [
        const SizedBox(height: 16),
        choice(EventPart.date, widget.date),
        const SizedBox(height: 8),
        choice(EventPart.all, widget.all),
      ],
    );
  }
}

/// Asks before [action] is done, and does it. The page that has [actions] says
/// what became of it. [shown] is the date on it.
void askHostAction(
  BuildContext context,
  WidgetRef ref, {
  required HostActionsProvider actions,
  required EventDetail event,
  required HostAction action,
  required EventDateRow? shown,
  required bool isHost,
}) {
  final host = ref.read(actions.notifier)..clear();
  unawaited(
    showEventSheet<void>(
      context,
      builder: (_) => _ActionSheet(
        actions: host,
        event: event,
        action: action,
        shown: shown,
        isHost: isHost,
      ),
    ),
  );
}

class _ActionSheet extends ConsumerStatefulWidget {
  const _ActionSheet({
    required this.actions,
    required this.event,
    required this.action,
    required this.shown,
    required this.isHost,
  });

  final HostActions actions;
  final EventDetail event;
  final HostAction action;
  final EventDateRow? shown;
  final bool isHost;

  @override
  ConsumerState<_ActionSheet> createState() => _ActionSheetState();
}

class _ActionSheetState extends ConsumerState<_ActionSheet> {
  bool _isSending = false;
  String? _failure;

  Future<void> _run() async {
    if (_isSending) return;
    setState(() {
      _isSending = true;
      _failure = null;
    });
    final failure = await widget.actions.run(
      widget.action,
      shown: widget.shown,
    );
    if (!mounted) return;
    if (failure == null) return closeSheet<void>(context);
    setState(() {
      _isSending = false;
      _failure = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final _ActionSheet(:action, :isHost, :actions) = widget;
    final page = eventDetailProvider(actions.slug, actions.viewer);
    ref
      // It was opened by someone else.
      ..listen(forumViewerProvider, (_, _) => closeSheet<void>(context))
      ..listen(page, (_, now) {
        final error = now.error;
        if (error is EventFailure && error.kind == FailureKind.gone) {
          closeSheet<void>(context);
        }
      });
    // How many it reaches can be another number after a failure.
    final event = ref.watch(page).value ?? widget.event;
    final (:act, :row) = action;
    final what = row == null
        ? event.title
        : dayText(
            row,
            event,
            DayStyle.short,
            viewerZone: ref.watch(viewerZoneProvider).value,
            now: ref.watch(eventsClockProvider)(),
          );
    final String title, text, confirm, back, busy;
    if (act == HostAct.cancel) {
      final part = row == null ? 'event' : 'date';
      title = 'Cancel $what?';
      text = row == null
          ? cancelText(event, isHost: isHost)
          : 'Anyone attending is told by push and email. ${othersText(event)}';
      confirm = 'Cancel $part';
      back = 'Keep $part';
      busy = 'Cancelling…';
    } else {
      final returning = event.repeat == null
          ? 'Its date returns'
          : 'Its upcoming dates return, except any cancelled on their own';
      title = 'Put $what back on?';
      text = row == null
          ? '$returning, and anyone attending is told.'
          : 'Anyone attending is told.';
      confirm = 'Put it back on';
      back = 'Keep it off';
      busy = 'Putting it back on…';
    }
    final about =
        row ?? (event.repeat == null ? event.upcomingDates.firstOrNull : null);
    final note = act == HostAct.restore ? about?.note ?? '' : '';
    final style = AppTypography.bodyLg.copyWith(color: context.canopy.ink2);
    return EventSheet(
      title: title,
      confirm: _isSending ? busy : confirm,
      back: back,
      danger: act == HostAct.cancel,
      busy: _isSending,
      error: _failure,
      onConfirm: _run,
      children: [
        const SizedBox(height: 8),
        Text(text, style: style),
        if (note.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '${isHost ? 'Your' : 'The'} note “$note” stays on the page.',
            style: style,
          ),
        ],
      ],
    );
  }
}
