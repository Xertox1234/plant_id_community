import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_surfaces.dart';
import '../../auth/return_address.dart';
import '../models/event.dart';
import '../models/thread_event.dart';
import '../providers/events_providers.dart';
import '../utils/event_dates.dart';
import '../utils/event_rows.dart';
import '../utils/events_clock.dart';
import '../utils/viewer_zone.dart';
import 'event_cover.dart';
import 'event_parts.dart';
import 'reply_buttons.dart';

/// What a screen reader comes to, in this order: the count before the buttons
/// that change it, although it is under them.
enum _Order {
  name,
  details,
  count,
  buttons,
  link;

  SemanticsSortKey get key => OrdinalSortKey(index.toDouble());
}

const _removed = 'The event this thread was about was removed.';

/// The event a forum thread was started for, with the viewer's reply to its next
/// date. Ported from web/src/components/forum/ThreadEventCard.tsx.
class ThreadEventCard extends ConsumerStatefulWidget {
  const ThreadEventCard({
    super.key,
    required this.event,
    required this.viewer,
    required this.title,
    required this.onOutdated,
  });

  final ThreadEvent event;

  /// `forumViewerProvider`'s value.
  final String? viewer;

  /// The thread's title, shown over the note once the event is removed. Until
  /// then the event's own name stands in for it.
  final Widget? title;

  /// A reply was refused because the date takes none any more: the event has to
  /// be read again.
  final VoidCallback onOutdated;

  @override
  ConsumerState<ThreadEventCard> createState() => _ThreadEventCardState();
}

class _ThreadEventCardState extends ConsumerState<ThreadEventCard>
    with AutomaticKeepAliveClientMixin {
  /// Replies sent from here and not yet settled.
  int _sending = 0;

  /// A reader who scrolls on still hears that a reply was refused, and finds it
  /// said here on coming back.
  @override
  bool get wantKeepAlive {
    if (_sending > 0) return true;
    return switch (widget.event) {
      RemovedThreadEvent() => false,
      final LiveThreadEvent event =>
        _failure(ref.read(_repliesOf(event))) != null,
    };
  }

  @override
  void didUpdateWidget(ThreadEventCard old) {
    super.didUpdateWidget(old);
    final (before, now) = (old.event, widget.event);
    if (before is! LiveThreadEvent || identical(before, now)) return;
    // Only what the reader's own refused reply has brought.
    final failure = _failure(ref.read(_repliesOf(before)));
    final refused = before.nextDate?.uuid;
    if (failure == null || failure.row.uuid != refused) return;
    if (!failure.isClosed && !failure.isDateGone) return;
    final text = switch (now) {
      RemovedThreadEvent() => _removed,
      LiveThreadEvent(:final summary, :final nextDate) =>
        // The refusal has said it.
        failure.code == 'not_live' && summary.status == EventStatus.cancelled
            ? null
            : _closedState(now)?.text ??
                  (nextDate!.uuid == refused
                      ? null
                      // The button under the finger now means another day.
                      : 'Next date: ${_day(nextDate, summary, DayStyle.long)}, '
                            '${_time(nextDate, summary)}'),
    };
    if (text != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _announce(text));
    }
  }

  EventRepliesProvider _repliesOf(LiveThreadEvent event) =>
      eventRepliesProvider(event.summary.slug, widget.viewer);

  /// The event's page shares the replies, and what fails there is said there.
  ReplyFailure? _failure(EventRepliesState replies) =>
      replies.failure?.from == this ? replies.failure : null;

  void _announce(String text) {
    if (!mounted) return;
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        text,
        Directionality.of(context),
      ),
    );
  }

  String _day(EventDateRow row, EventSummary event, DayStyle style) => dayText(
    row,
    event,
    style,
    viewerZone: ref.read(viewerZoneProvider).value,
    now: ref.read(eventsClockProvider)(),
  );

  String _time(EventDateRow row, EventSummary event) =>
      timeWithZone(row, event, viewerZone: ref.read(viewerZoneProvider).value);

  void _onFailure(ReplyFailure? failure) {
    if (failure == null || failure.from != this) return;
    _announce(failure.text);
    // A cancelled date is told as a change, which has the event read again.
    if (failure.isClosed && failure.code != 'date_cancelled') {
      widget.onOutdated();
    }
  }

  Future<void> _reply(
    LiveThreadEvent event,
    EventDateRow row,
    Reply pressed,
  ) async {
    if (widget.viewer == null) {
      final here = GoRouterState.of(context).uri.toString();
      unawaited(pushSignIn(context, from: here));
      return;
    }
    _sending++;
    updateKeepAlive();
    await ref.read(_repliesOf(event).notifier).send(row, pressed, from: this);
    _sending--;
    if (mounted) updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return switch (widget.event) {
      RemovedThreadEvent() => _buildRemoved(context),
      final LiveThreadEvent event => _buildEvent(context, event),
    };
  }

  Widget _buildRemoved(BuildContext context) {
    final ink = context.canopy.ink2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.title case final title?) ...[
          title,
          const SizedBox(height: 12),
        ],
        Semantics(
          container: true,
          child: CanopyCard(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(
                  LucideIcons.calendarX2,
                  size: AppSpacing.iconMD,
                  color: ink,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _removed,
                    style: AppTypography.bodyLg.copyWith(color: ink),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEvent(BuildContext context, LiveThreadEvent event) {
    final provider = _repliesOf(event);
    final replies = ref.watch(provider);
    ref.listen(
      provider.select((state) => state.failure),
      (_, failure) => _onFailure(failure),
    );
    // For the times, which read it.
    final hasZone = ref.watch(viewerZoneProvider).hasValue;

    final LiveThreadEvent(:summary, :nextDate, :lastDate) = event;
    final closed = _closedState(event);
    final open = closed == null ? nextDate : null;
    final place = placeText(summary);
    final canopy = context.canopy;
    final ink = Theme.of(context).colorScheme.onSurface;
    final soft = AppTypography.body.copyWith(color: canopy.ink2);
    final lines = [
      if (open != null)
        Line(
          icon: LucideIcons.calendarDays,
          text: hasZone
              ? '${_day(open, summary, DayStyle.short)}, '
                    '${_time(open, summary)}'
              : '',
          strong: true,
        ),
      if (summary.isOnline)
        const Line(icon: LucideIcons.video, text: 'Online')
      else if (place.isNotEmpty)
        Line(icon: LucideIcons.mapPin, text: place),
      if (open != null && summary.repeatText.isNotEmpty)
        Line(icon: LucideIcons.repeat, text: summary.repeatText),
    ];
    final failure = _failureText(replies, event);

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: CanopyCard(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            EventCover(
              url: summary.coverUrl,
              categorySlug: summary.category.slug,
              height: summary.coverUrl == null ? 88 : 160,
              radius: 0,
              muted: closed != null,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    container: true,
                    header: true,
                    sortKey: _Order.name.key,
                    child: Text(
                      summary.title,
                      style: AppTypography.h2.copyWith(color: ink),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Semantics(
                    container: true,
                    sortKey: _Order.details.key,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (i, line) in lines.indexed) ...[
                          if (i > 0) const SizedBox(height: 6),
                          line,
                        ],
                        const SizedBox(height: 14),
                        if (closed != null) ...[
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Icon(
                                  closed.icon,
                                  size: AppSpacing.iconMD,
                                  color: closed.isTrouble
                                      ? Theme.of(context).colorScheme.error
                                      : canopy.ink2,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  closed.text,
                                  style: AppTypography.lead.copyWith(
                                    color: ink,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (summary.status == EventStatus.live &&
                              event.ended &&
                              lastDate != null)
                            Text(
                              '${summary.repeatText.isEmpty ? 'It was on' : 'The last date was'} '
                              '${_day(lastDate, summary, DayStyle.short)}.',
                              style: soft,
                            ),
                        ],
                      ],
                    ),
                  ),
                  if (open != null)
                    Semantics(
                      container: true,
                      explicitChildNodes: true,
                      sortKey: _Order.buttons.key,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ReplyButtons(
                            reply: replies.withReply(open).myReply,
                            busy: replies.sending.containsKey(open.uuid),
                            onReply: (pressed) =>
                                unawaited(_reply(event, open, pressed)),
                          ),
                          // Announced as it comes.
                          if (failure != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              failure,
                              style: soft.copyWith(
                                color: ink,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  _Foot(
                    count: open == null
                        ? null
                        : '${open.attendingCount} attending'
                              '${widget.viewer == null ? '. Sign in to reply.' : ''}',
                    slug: summary.slug,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Why the last reply from here was not taken. The card may have moved on to
  /// another date by then.
  String? _failureText(EventRepliesState replies, LiveThreadEvent event) {
    final failure = _failure(replies);
    if (failure == null) return null;
    if (failure.isDateGone || failure.row.uuid == event.nextDate?.uuid) {
      return failure.text;
    }
    final day = _day(failure.row, event.summary, DayStyle.long);
    return '$day: ${failure.text}';
  }
}

/// Why there is no date to reply to; null while there is one. A date refused as
/// cancelled stays until the next is known: its buttons are the way to try again.
({IconData icon, bool isTrouble, String text})? _closedState(
  LiveThreadEvent event,
) {
  if (event.summary.status == EventStatus.cancelled) {
    return (
      icon: LucideIcons.calendarX2,
      isTrouble: true,
      text: 'This event is cancelled',
    );
  }
  if (event.nextDate != null) return null;
  return event.ended
      ? (icon: LucideIcons.clock, isTrouble: false, text: 'This event is over')
      : (
          icon: LucideIcons.calendarX2,
          isTrouble: false,
          text: 'No dates are on right now',
        );
}

/// How many are attending, and the way to the event's page: under each other
/// where they do not fit on one line.
class _Foot extends StatelessWidget {
  const _Foot({required this.count, required this.slug});

  final String? count;
  final String slug;

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final link = Semantics(
      container: true,
      sortKey: _Order.link.key,
      child: TextButton(
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size(48, 48),
          foregroundColor: ink,
        ),
        onPressed: () => unawaited(context.push(eventPath(slug))),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                'View event',
                style: AppTypography.buttonSm.copyWith(color: ink),
              ),
            ),
            const Icon(LucideIcons.chevronRight, size: 18),
          ],
        ),
      ),
    );
    final count = this.count;
    if (count == null) {
      return Align(alignment: AlignmentDirectional.centerEnd, child: link);
    }
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        Padding(
          // Off the buttons, where the link has gone under it.
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Semantics(
            container: true,
            sortKey: _Order.count.key,
            child: Text(
              count,
              style: AppTypography.body.copyWith(color: context.canopy.ink2),
            ),
          ),
        ),
        link,
      ],
    );
  }
}
