/// Day and time text for events. Ported from web/src/utils/eventDates.ts.
///
/// An in-person event reads in its own zone, taken from the API's `localStart`
/// and `localEnd` strings. Never work those times out from the instants: the
/// zone data built into an app can be older than a clock rule, as when Alberta
/// stopped changing its clocks. An online event reads in the viewer's zone, or
/// in its own if the phone's is unknown.
library;

import 'package:intl/intl.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../models/event.dart';

enum DayStyle { long, short }

/// Null if the zone data does not know the name. Loads the data only when
/// nothing has: loading it again would reset the local zone the care reminders
/// set.
tz.Location? _location(String? zone) {
  if (zone == null) return null;
  if (!tz.timeZoneDatabase.isInitialized) tz_data.initializeTimeZones();
  return tz.timeZoneDatabase.locations[zone];
}

/// An instant as wall time in `zone`, in the form the API uses; null if unknown.
String? wallIn(String? zone, DateTime instant) {
  final location = _location(zone);
  if (location == null) return null;
  final t = tz.TZDateTime.from(instant, location);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)}'
      'T${two(t.hour)}:${two(t.minute)}';
}

/// The wall times to show, "2026-12-26T09:00".
({String start, String end}) _wall(
  EventDateRow row,
  EventSummary event,
  String? viewerZone,
) {
  final asSent = (start: row.localStart, end: row.localEnd);
  // All-day dates are days, not moments. In the event's own zone the API's
  // strings are right even where the app's zone data is old.
  if (!event.isOnline || event.allDay || event.timezone == viewerZone) {
    return asSent;
  }
  final start = wallIn(viewerZone, row.startsAt);
  final end = wallIn(viewerZone, row.endsAt);
  return start != null && end != null ? (start: start, end: end) : asSent;
}

String _placeTime(EventSummary event) =>
    event.city.isEmpty ? 'local time there' : '${event.city} time';

/// The website's names for the zones its form offers. Dart has none: the zone
/// data only knows abbreviations.
const _zoneNames = {
  'America/St_Johns': 'Newfoundland Time',
  'America/Halifax': 'Atlantic Time',
  'America/Moncton': 'Atlantic Time',
  'America/Toronto': 'Eastern Time',
  'America/Winnipeg': 'Central Time',
  'America/Regina': 'Central Standard Time',
  'America/Edmonton': 'Mountain Time',
  'America/Vancouver': 'Pacific Time',
  'America/Whitehorse': 'Yukon Time',
  'America/New_York': 'Eastern Time',
  'America/Chicago': 'Central Time',
  'America/Denver': 'Mountain Time',
  'America/Phoenix': 'Mountain Standard Time',
  'America/Los_Angeles': 'Pacific Time',
  'America/Anchorage': 'Alaska Time',
  'Pacific/Honolulu': 'Hawaii-Aleutian Standard Time',
  'America/Mexico_City': 'Central Standard Time',
  'America/Cancun': 'Eastern Standard Time',
  'America/Mazatlan': 'Mexican Pacific Standard Time',
  'America/Hermosillo': 'Mexican Pacific Standard Time',
  'America/Tijuana': 'Pacific Time',
};

/// "Mountain Time", for an online event shown in its own zone.
String _zoneTime(EventSummary event) =>
    _zoneNames[event.timezone] ?? _placeTime(event);

/// "2026-12-26" of a wall time.
String dayOf(String local) =>
    local.length < 10 ? local : local.substring(0, 10);

/// "09:00" of a wall time; empty if it has none.
String clockOf(String local) =>
    local.length < 16 ? '' : local.substring(11, 16);

/// The day at midnight UTC, only for counting and naming days in UTC.
DateTime utcDay(String day) =>
    DateTime.tryParse('${day}T00:00:00Z') ??
    DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

/// [day] moved by [count] days on the calendar.
String addDays(String day, int count) =>
    utcDay(day).add(Duration(days: count)).toIso8601String().substring(0, 10);

/// A day of [utcDay] in words, by an `intl` pattern.
String formatDay(String pattern, DateTime day) =>
    DateFormat(pattern, 'en_US').format(day);

String _monthDay(String day) => formatDay('MMM d', utcDay(day));

/// "15:00" → "3:00 PM"
String clockText(String clock) {
  final parts = clock.split(':');
  final h = int.tryParse(parts.first) ?? 0;
  final minutes = parts.length > 1 ? parts[1] : '00';
  final hour = h % 12 == 0 ? 12 : h % 12;
  return '$hour:$minutes ${h < 12 ? 'AM' : 'PM'}';
}

/// Longer than 24 hours by the clock, so more than one day or one night.
bool _spansDays(String start, String end) {
  final nextDay = addDays(dayOf(start), 1);
  final last = dayOf(end).compareTo(nextDay);
  return last > 0 || (last == 0 && clockOf(end).compareTo(clockOf(start)) > 0);
}

/// The YYYY-MM-DD the row is listed under.
String dayKey(DateCard row, {required String? viewerZone}) =>
    dayOf(_wall(row, row.event, viewerZone).start);

/// "Dec 26" and "Saturday"; "Jan 2, 2027" when that is not this year.
({String date, String weekday}) dayHeading(
  String key, {
  required DateTime now,
}) {
  final day = utcDay(key);
  final pattern = day.year == now.toLocal().year ? 'MMM d' : 'MMM d, y';
  return (date: formatDay(pattern, day), weekday: formatDay('EEEE', day));
}

/// "Saturday, December 26", or short "Sat, Dec 26", with the year when it is
/// not this one.
String dayName(String key, DayStyle style, {required DateTime now}) {
  final day = utcDay(key);
  final pattern = style == DayStyle.long ? 'EEEE, MMMM d' : 'EEE, MMM d';
  final year = day.year == now.toLocal().year ? '' : ', y';
  return formatDay('$pattern$year', day);
}

/// [dayName] of the date. An all-day event of several days gives its first and
/// last. One with hours gives the first only: [timeText] names the day it ends.
String dayText(
  EventDateRow row,
  EventSummary event,
  DayStyle style, {
  required String? viewerZone,
  required DateTime now,
}) {
  String name(String key) => dayName(key, style, now: now);
  final wall = _wall(row, event, viewerZone);
  final first = dayOf(wall.start);
  final last = event.allDay ? addDays(dayOf(wall.end), -1) : first;
  return last.compareTo(first) > 0
      ? '${name(first)} to ${name(last)}'
      : name(first);
}

/// "Dec" and "26", for the calendar tile.
({String month, String day}) dayTile(
  EventDateRow row,
  EventSummary event, {
  required String? viewerZone,
}) {
  final day = utcDay(dayOf(_wall(row, event, viewerZone).start));
  return (month: formatDay('MMM', day), day: formatDay('d', day));
}

/// "9:00 AM to 3:00 PM" or "All day". [zoneNote] says whose time it is.
String timeText(
  EventDateRow row,
  EventSummary event, {
  required String? viewerZone,
}) {
  if (event.allDay) return 'All day';
  final (:start, :end) = _wall(row, event, viewerZone);
  final endDay = _spansDays(start, end) ? '${_monthDay(dayOf(end))}, ' : '';
  return '${clockText(clockOf(start))} to $endDay${clockText(clockOf(end))}';
}

/// "9:00 AM", "7:00 PM your time", "All day", or "Until Jan 3" while happening
/// now.
String cardTime(
  EventDateRow row,
  EventSummary event, {
  required DateTime now,
  required String? viewerZone,
}) {
  final wall = _wall(row, event, viewerZone);
  if (isHappeningNow(row, now: now)) {
    // Midnight ends the day before. Where a clock change skips midnight it reads
    // 01:00, which the API's strings do not tell from a date that kept its
    // hours.
    final last = clockOf(wall.end) == '00:00'
        ? addDays(dayOf(wall.end), -1)
        : dayOf(wall.end);
    // No year: an event lasts at most 60 days.
    return 'Until ${_monthDay(last)}';
  }
  if (event.allDay) return 'All day';
  final start = clockText(clockOf(wall.start));
  if (!event.isOnline) return start;
  // With no known zone, `_wall` gave the event's own time.
  final yours = _location(viewerZone) != null;
  return '$start ${yours ? 'your time' : _zoneTime(event)}';
}

/// Whether a date lasting several days is under way. A date of one day, or one
/// night, stays under its own day in the list.
bool isHappeningNow(EventDateRow row, {required DateTime now}) =>
    !row.cancelled &&
    _spansDays(row.localStart, row.localEnd) &&
    !now.isBefore(row.startsAt) &&
    now.isBefore(row.endsAt);

/// Whose time [timeText] gives: "Calgary time", or "your time" for an online
/// event. Empty when both zones read the same as the date starts. In person it
/// is never the zone's name: Denver is on "Mountain Time" too, an hour behind
/// Calgary in winter.
String zoneNote(
  EventSummary event,
  EventDateRow row, {
  required String? viewerZone,
}) {
  if (event.allDay || viewerZone == event.timezone) return '';
  final viewerStart = wallIn(viewerZone, row.startsAt);
  if (viewerStart == row.localStart) return '';
  if (!event.isOnline) return _placeTime(event);
  return viewerStart != null ? 'your time' : _zoneTime(event);
}

/// "9:00 AM to 3:00 PM", then whose time it is if that is not plain.
String timeWithZone(
  EventDateRow row,
  EventSummary event, {
  required String? viewerZone,
}) {
  final time = timeText(row, event, viewerZone: viewerZone);
  final note = zoneNote(event, row, viewerZone: viewerZone);
  return note.isEmpty ? time : '$time $note';
}
