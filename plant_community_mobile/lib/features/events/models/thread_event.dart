/// The event in a forum topic, `event` in the topic's JSON
/// (backend/apps/events_host/topics.py).
library;

import 'package:flutter/foundation.dart' show immutable;

import 'event.dart';

/// The event that a forum thread was started for.
@immutable
sealed class ThreadEvent {
  const ThreadEvent();

  /// Null for a thread without an event, or whose host the viewer has blocked.
  static ThreadEvent? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    if (json['status'] == 'removed') return const RemovedThreadEvent();
    final summary = EventSummary.fromJson(json);
    if (summary.slug.isEmpty) return null;
    EventDateRow? date(String key) => switch (json[key]) {
      final Map<String, dynamic> row => EventDateRow.fromJson(row),
      _ => null,
    };
    return LiveThreadEvent(
      summary: summary,
      ended: json['ended'] == true,
      nextDate: date('next_date'),
      lastDate: date('last_date'),
    );
  }
}

/// Staff removed the event. Nothing else is told of it.
class RemovedThreadEvent extends ThreadEvent {
  const RemovedThreadEvent();
}

/// An event that is up, cancelled ones included.
class LiveThreadEvent extends ThreadEvent {
  const LiveThreadEvent({
    required this.summary,
    this.ended = false,
    this.nextDate,
    this.lastDate,
  });

  final EventSummary summary;

  /// Every date is over.
  final bool ended;

  /// The first date that is on and is not over.
  final EventDateRow? nextDate;

  /// The latest date that was on and is over. Can be null when [ended].
  final EventDateRow? lastDate;
}
