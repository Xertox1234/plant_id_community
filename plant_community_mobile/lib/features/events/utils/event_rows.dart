/// The dates an event's page carries. `nextDate` repeats a row of
/// `upcomingDates`, or lies past its first 60, so changes go to every copy.
/// Ported from web/src/utils/eventRows.ts.
library;

import 'package:flutter/foundation.dart' show listEquals, mergeSort;

import '../models/event.dart';

/// How many upcoming dates the API lists; one asked for may follow, after a gap.
const _listed = 60;

/// Where an event is, on one line; empty when no place is given.
String placeText(EventSummary event) => [
  event.venueName,
  event.city,
  event.region,
].where((part) => part.isNotEmpty).join(', ');

EventDateRow? findDate(EventDetail event, String? uuid) => [
  ?event.nextDate,
  ...event.upcomingDates,
  ...event.pastDates,
].where((row) => row.uuid == uuid).firstOrNull;

/// The date asked for, else the next one on, else the newest past one.
EventDateRow? shownDate(EventDetail event, String? uuid) {
  final asked = findDate(event, uuid) ?? event.nextDate;
  if (asked != null) return asked;
  // A cancelled event has no next date: what was called off matters more than
  // what was.
  final (first, second) = event.status == EventStatus.cancelled
      ? (event.upcomingDates, event.pastDates)
      : (event.pastDates, event.upcomingDates);
  return first.firstOrNull ?? second.firstOrNull;
}

/// Whether the date has ended, also if that was after the event was read.
bool isOver(EventDetail event, EventDateRow row, DateTime now) =>
    event.pastDates.any((past) => past.uuid == row.uuid) ||
    !row.endsAt.isAfter(now);

/// Whether the times of this date alone can be changed; if not, its note can.
bool canRetime(EventDetail event, EventDateRow row, DateTime now) =>
    !event.allDay &&
    event.status == EventStatus.live &&
    !row.cancelled &&
    row.startsAt.isAfter(now);

/// `event` with every copy of the date `uuid` passed through `patch`.
EventDetail patchDate(
  EventDetail event,
  String uuid,
  EventDateRow Function(EventDateRow row) patch,
) {
  EventDateRow one(EventDateRow row) => row.uuid == uuid ? patch(row) : row;
  final next = event.nextDate;
  return event.copyWith(
    nextDate: next == null ? null : one(next),
    upcomingDates: event.upcomingDates.map(one).toList(),
    pastDates: event.pastDates.map(one).toList(),
  );
}

/// `rows` and those of `more` they lack, soonest first.
List<EventDateRow> _merge(
  List<EventDateRow> rows,
  Iterable<EventDateRow> more,
) {
  final have = {for (final row in rows) row.uuid};
  final all = [...rows, ...more.where((row) => !have.contains(row.uuid))];
  mergeSort(all, compare: (a, b) => a.startsAt.compareTo(b.startsAt));
  return all;
}

/// `event` with one more date, which it does not list.
EventDetail withDate(
  EventDetail event,
  EventDateRow row, {
  required bool over,
}) => over
    ? event.copyWith(pastDates: [...event.pastDates, row])
    : event.copyWith(upcomingDates: _merge(event.upcomingDates, [row]));

bool _isSameSchedule(EventDetail a, EventDetail b) =>
    a.allDay == b.allDay &&
    a.startDate == b.startDate &&
    a.startTime == b.startTime &&
    a.endDate == b.endDate &&
    a.endTime == b.endTime &&
    a.timezone == b.timezone &&
    a.repeat?.interval == b.repeat?.interval &&
    listEquals(a.repeat?.weekdays, b.repeat?.weekdays) &&
    a.repeat?.until == b.repeat?.until;

/// A fresh `event` with the dates `prev` had loaded past the first 60. The API
/// lists the date `asked` for if there is one, so if it is not here, it is gone.
///
/// Cancelling an event, putting it back on or changing its schedule changes its
/// dates too: then `prev` has none that are right still.
EventDetail withLaterDates(EventDetail event, EventDetail prev, String? asked) {
  if (event.status != prev.status || !_isSameSchedule(event, prev)) {
    return event;
  }
  final rows = event.upcomingDates;
  if (rows.isEmpty || event.upcomingDatesCount <= rows.length) return event;
  final last = rows.length > _listed ? rows[_listed - 1] : rows.last;
  final later = prev.upcomingDates.where(
    (row) => row.uuid != asked && row.startsAt.isAfter(last.startsAt),
  );
  return event.copyWith(upcomingDates: _merge(rows, later));
}

/// [withLaterDates], with the past dates `prev` had loaded too: only the last 10
/// are listed.
EventDetail withKeptDates(EventDetail event, EventDetail prev, String? asked) {
  final merged = withLaterDates(event, prev, asked);
  final kept = prev.pastDates.where(
    (row) => row.uuid != asked && findDate(merged, row.uuid) == null,
  );
  final past = [...merged.pastDates, ...kept];
  mergeSort(past, compare: (a, b) => b.startsAt.compareTo(a.startsAt));
  return merged.copyWith(pastDates: past);
}

/// `event` without the date `uuid`, which was taken off.
EventDetail withoutDate(EventDetail event, String uuid) {
  bool stays(EventDateRow row) => row.uuid != uuid;
  final upcoming = event.upcomingDates.where(stays).toList();
  final next = event.nextDate?.uuid == uuid
      ? upcoming.where((row) => !row.cancelled).firstOrNull
      : event.nextDate;
  return event.copyWith(
    nextDate: next,
    clearNextDate: next == null,
    upcomingDates: upcoming,
    upcomingDatesCount:
        event.upcomingDatesCount -
        (event.upcomingDates.length - upcoming.length),
    pastDates: event.pastDates.where(stays).toList(),
  );
}

/// Adds every upcoming date `rows` has and the event lacks: then it has them all.
EventDetail addAllDates(EventDetail event, List<EventDateRow> rows) {
  final past = {for (final row in event.pastDates) row.uuid};
  final upcoming = _merge(
    event.upcomingDates,
    rows.where((row) => !past.contains(row.uuid)),
  );
  return event.copyWith(
    upcomingDates: upcoming,
    upcomingDatesCount: upcoming.length,
  );
}
