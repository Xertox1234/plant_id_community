import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_accents.dart';
import '../../../shared/widgets/canopy_surfaces.dart';
import '../models/event.dart';
import '../providers/events_providers.dart';
import 'attendees_list.dart';
import 'event_parts.dart';
import 'reply_buttons.dart';

/// The viewer's reply to one date and who else is attending, or why the date
/// takes no replies.
class ReplyCard extends ConsumerStatefulWidget {
  const ReplyCard({
    super.key,
    required this.event,
    required this.row,
    required this.day,
    required this.over,
    required this.attendees,
    required this.busy,
    required this.failure,
    required this.nextDay,
    required this.onReply,
    this.onRestore,
  });

  final EventDetail event;

  /// The date shown, with the reply now being sent.
  final EventDateRow row;

  /// "Saturday, December 26", the date shown.
  final String day;
  final bool over;

  /// Null for a viewer who is signed out: names are for members.
  final EventAttendeesProvider? attendees;
  final bool busy;

  /// Why the last reply was not taken.
  final String? failure;

  /// "Saturday, January 9", the next date that is on, if it is another one.
  final String? nextDay;
  final ValueChanged<Reply> onReply;

  /// Puts a cancelled date back on. Null for whoever may not.
  final VoidCallback? onRestore;

  @override
  ConsumerState<ReplyCard> createState() => _ReplyCardState();
}

class _ReplyCardState extends ConsumerState<ReplyCard> {
  /// Whether the names are open. They stay so on the way to another date.
  bool _isOpen = false;

  @override
  Widget build(BuildContext context) {
    final ReplyCard(:event, :row, :over, :failure, :nextDay) = widget;
    final next = nextDay == null ? null : 'The next one is on $nextDay.';
    final isEventOff = event.status == EventStatus.cancelled;
    if (isEventOff || row.cancelled) {
      return Trouble(
        icon: LucideIcons.calendarX2,
        title: isEventOff
            ? 'This event is cancelled'
            : 'This date is cancelled',
        lines: [
          if (row.cancelled && row.note.isNotEmpty) row.note,
          if (isEventOff) ...[
            'Anyone who was attending has been told.',
            if (event.canEdit)
              'You can still edit the page, for example to say why.',
          ] else
            ?next,
        ],
        action: isEventOff || widget.onRestore == null
            ? null
            : 'Put it back on',
        actionName: 'Put it back on: ${widget.day}',
        onAction: isEventOff ? null : widget.onRestore,
      );
    }

    final canopy = context.canopy;
    final ink = Theme.of(context).colorScheme.onSurface;
    final soft = AppTypography.body.copyWith(color: canopy.ink2);
    final attendees = widget.attendees;
    final heading = AppTypography.lead.copyWith(
      color: ink,
      fontWeight: FontWeight.w600,
    );
    final headingLine =
        MediaQuery.textScalerOf(context).scale(heading.fontSize!) *
        heading.height!;
    final title = over
        ? (next == null ? 'This event is over' : 'This date is over')
        : switch (row.myReply) {
            null => 'Will you be there?',
            Reply.attending => 'You’re attending',
            Reply.notAttending => 'You’re not attending',
          };
    return CanopyCard(
      // The count is 48 to press, so 12 of what is above and below is its own.
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              children: [
                Padding(
                  // None below, for a count that goes under it.
                  padding: const EdgeInsets.only(top: 12),
                  child: Semantics(
                    container: true,
                    liveRegion: true,
                    child: Text(title, style: heading),
                  ),
                ),
                _Count(
                  // Level with the title where they share a line.
                  minHeight: math.max(48, headingLine + 24),
                  count: row.attendingCount,
                  attendees: attendees,
                  isOpen: _isOpen,
                  onTap: () => setState(() => _isOpen = !_isOpen),
                ),
              ],
            ),
          ),
          if (over) ...[
            if (next != null) Text(next, style: soft),
          ] else ...[
            ReplyButtons(
              reply: row.myReply,
              busy: widget.busy,
              onReply: widget.onReply,
            ),
            // The page announces it.
            if (failure != null) ...[
              const SizedBox(height: 10),
              Text(
                failure,
                style: soft.copyWith(color: ink, fontWeight: FontWeight.w500),
              ),
            ],
            if (attendees == null) ...[
              const SizedBox(height: 10),
              Text(
                'Sign in to reply and see who’s attending.',
                style: AppTypography.bodySm.copyWith(color: canopy.ink2),
              ),
            ],
          ],
          if (attendees != null && _isOpen) ...[
            const SizedBox(height: 14),
            const CanopyGroupedCardDivider(),
            const SizedBox(height: 12),
            AttendeesList(
              key: ValueKey(row.uuid),
              provider: attendees,
              count: row.attendingCount,
            ),
          ],
        ],
      ),
    );
  }
}

/// How many are attending, after a few of their faces. For a member it opens
/// the names.
class _Count extends ConsumerWidget {
  const _Count({
    required this.minHeight,
    required this.count,
    required this.attendees,
    required this.isOpen,
    required this.onTap,
  });

  final double minHeight;
  final int count;
  final EventAttendeesProvider? attendees;
  final bool isOpen;
  final VoidCallback onTap;

  static const _size = 24.0;
  static const _step = 17.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = attendees;
    final people = provider == null
        ? const <MemberCard>[]
        : ref.watch(provider).value?.items.take(3).toList() ?? const [];
    final text = '$count attending';
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (people.isNotEmpty) ...[
            SizedBox(
              width: _size + _step * (people.length - 1),
              height: _size,
              child: Stack(
                children: [
                  for (final (i, person) in people.indexed)
                    Positioned(
                      left: _step * i,
                      child: Face(
                        username: person.username,
                        avatarUrl: person.avatarUrl,
                        size: _size,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              text,
              style: AppTypography.body.copyWith(
                color: context.canopy.ink2,
                decoration: provider == null ? null : TextDecoration.underline,
              ),
            ),
          ),
        ],
      ),
    );
    if (provider == null) return row;
    return Semantics(
      container: true,
      button: true,
      expanded: isOpen,
      label: text,
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(onTap: onTap, child: row),
    );
  }
}
