/// The list's timeline: its rows by day, and one day of it.
library;

import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../models/event.dart';
import '../utils/event_dates.dart';

/// What is happening now, then each day by its [dayKey].
typedef EventTimeline = ({
  List<DateCard> live,
  List<MapEntry<String, List<DateCard>>> days,
});

/// The API orders by instant, and two zones can put one instant on two days, so
/// the days are sorted here. So are a day's rows: an edit can change a time
/// while the list is open. A date can end then too, and is left out of what is
/// coming up.
EventTimeline eventTimeline(
  List<DateCard> rows, {
  required EventsWhen when,
  required DateTime now,
  required String? viewerZone,
}) {
  final isPast = when == EventsWhen.past;
  final live = <DateCard>[];
  final days = <String, List<DateCard>>{};
  for (final row in rows) {
    if (!isPast && !row.endsAt.isAfter(now)) continue;
    if (!isPast && isHappeningNow(row, now: now)) {
      live.add(row);
    } else {
      (days[dayKey(row, viewerZone: viewerZone)] ??= []).add(row);
    }
  }
  int inOrder<T extends Comparable<Object>>(T a, T b) =>
      isPast ? b.compareTo(a) : a.compareTo(b);
  for (final day in days.values) {
    day.sort((a, b) => inOrder(a.startsAt, b.startsAt));
  }
  return (
    live: live,
    days: days.entries.toList()..sort((a, b) => inOrder(a.key, b.key)),
  );
}

/// A day on the timeline: a dot on the line, its heading and its cards.
class EventDay extends StatelessWidget {
  const EventDay({
    super.key,
    required this.title,
    this.weekday = '',
    this.live = false,
    required this.cards,
  });

  final String title;
  final String weekday;

  /// Happening now.
  final bool live;
  final List<Widget> cards;

  @override
  Widget build(BuildContext context) {
    final canopy = context.canopy;
    return Stack(
      children: [
        Positioned(
          left: 4,
          top: 12,
          bottom: 0,
          width: 1,
          child: ColoredBox(color: canopy.line2),
        ),
        Positioned(
          left: 0,
          top: 7,
          width: 9,
          height: 9,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: live ? canopy.statusWarn : canopy.leaf,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 22, bottom: 26),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                container: true,
                header: true,
                child: Text.rich(
                  TextSpan(
                    text: title,
                    children: [
                      if (weekday.isNotEmpty)
                        TextSpan(
                          text: '  $weekday',
                          style: AppTypography.bodySm.copyWith(
                            color: canopy.ink2,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                    ],
                  ),
                  semanticsLabel: weekday.isEmpty ? null : '$title, $weekday',
                  style: AppTypography.bodyLg.copyWith(
                    color: Theme.of(context).colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final card in cards) ...[const SizedBox(height: 10), card],
            ],
          ),
        ),
      ],
    );
  }
}
