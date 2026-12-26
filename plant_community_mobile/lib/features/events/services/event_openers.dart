/// What the event page hands to the phone. Tests replace these.
library;

import 'dart:ui' show Rect;

import 'package:add_2_calendar/add_2_calendar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/event.dart';
import 'events_api.dart' show eventWebUri;

/// Opens the phone's share sheet for a link. An iPad shows it as a bubble, and
/// needs the button it comes from.
final eventShareProvider = Provider<Future<void> Function(Uri, Rect? origin)>(
  (ref) => (uri, origin) async {
    await SharePlus.instance.share(
      ShareParams(uri: uri, sharePositionOrigin: origin),
    );
  },
);

/// Opens a link outside the app, and says whether it opened.
final eventBrowserProvider = Provider<Future<bool> Function(Uri)>(
  (ref) =>
      (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
);

/// Opens the phone's own new-event screen, filled in. False on Android means
/// no app could take it; on an iPhone that it was cancelled, refused or could
/// not open. Only the time it takes tells those apart: a no at once means that
/// no screen was shown.
final eventCalendarProvider = Provider<Future<bool> Function(CalendarEntry)>(
  (ref) =>
      (entry) => Add2Calendar.addEvent2Cal(
        toCalendarEvent(entry, defaultTargetPlatform),
      ),
);

/// One date of an event, for a calendar. It says what the server's calendar
/// file says (`calendar_file.py` in backend/packages/wagtail_events), which
/// names nobody.
@immutable
class CalendarEntry {
  const CalendarEntry({
    required this.title,
    required this.startsAt,
    required this.endsAt,
    required this.timezone,
    this.days,
    this.place = '',
    this.description = '',
    required this.link,
  });

  factory CalendarEntry.of(EventDetail event, EventDateRow row) {
    String join(List<String> parts, String separator) =>
        parts.where((part) => part.isNotEmpty).join(separator);
    ({DateTime first, DateTime last})? days;
    if (event.allDay) {
      final first = _day(row.localStart);
      // It ends at midnight after its last day, unless it kept its hours from
      // before the event became all-day.
      final last = _day(row.localEnd, -1);
      days = (first: first, last: last.isBefore(first) ? first : last);
    }
    return CalendarEntry(
      title: event.title,
      startsAt: row.startsAt,
      endsAt: row.endsAt,
      timezone: event.timezone,
      days: days,
      place: event.isOnline
          ? event.onlineUrl
          : join([
              event.venueName,
              event.address,
              event.city,
              event.region,
            ], ', '),
      description: join([event.description, row.note], '\n\n'),
      // Always with its date: without one the link opens the next date.
      link: eventWebUri(event.slug, date: row.uuid),
    );
  }

  final String title;

  /// Instants, in UTC.
  final DateTime startsAt;
  final DateTime endsAt;

  /// An IANA zone name.
  final String timezone;

  /// Set for an all-day event, which is days and not moments: midnight UTC of
  /// the first and the last day the event page names, the same day for a date
  /// of one day.
  final ({DateTime first, DateTime last})? days;
  final String place;
  final String description;
  final Uri link;

  /// The day of "2026-12-26T09:00", [offset] days on.
  static DateTime _day(String local, [int offset = 0]) {
    final day = DateTime.parse('${local}Z');
    return DateTime.utc(day.year, day.month, day.day + offset);
  }
}

@visibleForTesting
Event toCalendarEvent(CalendarEntry entry, TargetPlatform platform) {
  final isAndroid = platform == TargetPlatform.android;
  final days = entry.days;
  final (start, end, timezone) = switch (days) {
    null => (entry.startsAt, entry.endsAt, entry.timezone),
    // Android counts all-day time in UTC, up to the midnight after.
    (:final first, :final last) when isAndroid => (
      first,
      last.add(const Duration(days: 1)),
      'UTC',
    ),
    // An iPhone reads the days in its own zone. An end at midnight would leave
    // the last one out.
    (:final first, :final last) => (
      DateTime(first.year, first.month, first.day),
      DateTime(last.year, last.month, last.day, 23, 59, 59),
      null,
    ),
  };
  final description = [
    entry.description,
    // Android's screen has no field for it.
    if (isAndroid) '${entry.link}',
  ].where((part) => part.isNotEmpty).join('\n\n');
  return Event(
    title: entry.title,
    description: description.isEmpty ? null : description,
    location: entry.place.isEmpty ? null : entry.place,
    startDate: start,
    endDate: end,
    timeZone: timezone,
    allDay: days != null,
    iosParams: IOSParams(url: '${entry.link}'),
  );
}
