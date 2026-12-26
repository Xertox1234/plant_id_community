import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_accents.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../forum/widgets/forum_style.dart';
import '../models/event.dart';
import '../providers/events_providers.dart';
import '../utils/event_dates.dart';
import '../utils/event_errors.dart';
import 'event_parts.dart';

/// The dates still to come, or the past ones when there are no others. Empty
/// when the date shown is the only one.
class OtherDates extends ConsumerStatefulWidget {
  const OtherDates({
    super.key,
    required this.event,
    required this.shown,
    required this.viewer,
    required this.viewerZone,
    required this.now,
    required this.withReply,
    required this.onPick,
    required this.onRestore,
  });

  final EventDetail event;

  /// The uuid of the date on screen, left out here.
  final String shown;
  final String? viewer;
  final String? viewerZone;
  final DateTime now;

  /// Adds the reply being sent to a row.
  final EventDateRow Function(EventDateRow row) withReply;
  final ValueChanged<String> onPick;

  /// Puts a cancelled date back on.
  final ValueChanged<EventDateRow> onRestore;

  @override
  ConsumerState<OtherDates> createState() => _OtherDatesState();
}

class _OtherDatesState extends ConsumerState<OtherDates> {
  static const _first = 4;

  bool _isOpen = false;
  bool _isLoading = false;
  Object? _error;

  Future<void> _loadAll() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    Object? failure;
    try {
      await ref
          .read(eventDetailProvider(widget.event.slug, widget.viewer).notifier)
          .loadAllDates();
    } catch (e) {
      failure = e;
    }
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _error = failure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final event = widget.event;
    bool isOther(EventDateRow row) => row.uuid != widget.shown;
    final upcoming = event.upcomingDates.where(isOther).toList();
    final unloaded = event.upcomingDatesCount - event.upcomingDates.length;
    final past = upcoming.isEmpty && unloaded <= 0;
    final others = past ? event.pastDates.where(isOther).toList() : upcoming;
    final rows = _isOpen ? others : others.take(_first).toList();
    final hasMore = rows.length < others.length || (!past && unloaded > 0);
    if (others.isEmpty && !hasMore) return const SizedBox.shrink();

    final total = past ? event.pastDates.length : event.upcomingDatesCount;
    final error = _error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ForumSectionHeader(past ? 'Past dates' : 'Other dates'),
        CanopyGroupedCard(
          rows: [
            for (final row in rows)
              _DateRow(
                key: ValueKey(row.uuid),
                row: widget.withReply(row),
                day: dayText(
                  row,
                  event,
                  DayStyle.short,
                  viewerZone: widget.viewerZone,
                  now: widget.now,
                ),
                time: timeWithZone(row, event, viewerZone: widget.viewerZone),
                onTap: () => widget.onPick(row.uuid),
                onRestore: row.canRestore ?? false
                    ? () => widget.onRestore(row)
                    : null,
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 13,
                ),
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(
                    'The rest didn’t load. ${eventErrorText(error)}',
                    style: AppTypography.body.copyWith(
                      color: context.canopy.ink2,
                    ),
                  ),
                ),
              ),
            if (hasMore)
              _More(
                label: _isLoading
                    ? 'Loading…'
                    : error != null
                    ? 'Try again'
                    : 'Show all $total dates',
                onTap: _isLoading
                    ? null
                    : () {
                        setState(() => _isOpen = true);
                        if (!past && unloaded > 0) _loadAll();
                      },
              ),
          ],
        ),
      ],
    );
  }
}

class _DateRow extends StatelessWidget {
  const _DateRow({
    super.key,
    required this.row,
    required this.day,
    required this.time,
    required this.onTap,
    required this.onRestore,
  });

  final EventDateRow row;
  final String day;
  final String time;
  final VoidCallback onTap;

  /// Null for whoever may not, and for a date that is on.
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    final colors = Theme.of(context).colorScheme;
    final off = row.cancelled;
    final attending = row.myReply == Reply.attending;
    final under = off && row.note.isNotEmpty ? row.note : time;
    final count = '${row.attendingCount} attending';
    final small = AppTypography.bodySm.copyWith(color: canopy.ink2);
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          day,
          style: AppTypography.bodyLg.copyWith(
            color: off ? canopy.ink2 : colors.onSurface,
            fontWeight: FontWeight.w600,
            decoration: off ? TextDecoration.lineThrough : null,
          ),
        ),
        Text(under, style: small),
      ],
    );
    final state = off
        ? CanopyChip(
            label: 'Cancelled',
            tone: colors.error,
            icon: LucideIcons.calendarX2,
          )
        : attending
        ? CanopyChip(
            label: 'Attending',
            tone: canopy.statusOk,
            icon: LucideIcons.check,
          )
        : Text(count, style: small);
    final restore = onRestore;
    final date = CanopyPressable(
      onTap: onTap,
      semanticLabel: [
        day,
        under,
        if (off) 'cancelled' else if (attending) 'you’re attending' else count,
      ].join(', '),
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 13, 16, restore == null ? 13 : 8),
          // Beside words this large there is no room.
          child: textScaleOf(context) > 1.4
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [words, state],
                )
              : Row(
                  children: [
                    Expanded(child: words),
                    const SizedBox(width: 12),
                    state,
                  ],
                ),
        ),
      ),
    );
    if (restore == null) return date;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        date,
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 13),
          child: Semantics(
            container: true,
            button: true,
            label: 'Put it back on: $day',
            onTap: restore,
            excludeSemantics: true,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: ClayButton(
                label: 'Put it back on',
                variant: ClayButtonVariant.outline,
                size: ClayButtonSize.medium,
                fullWidth: true,
                wrap: true,
                onPressed: restore,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _More extends StatelessWidget {
  const _More({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => CanopyPressable(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.all(14),
      alignment: Alignment.center,
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: AppTypography.body.copyWith(
          color: Theme.of(context).colorScheme.onSurface,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}
