/// The event form's values: where they start, what is wrong with them and what
/// is sent. Ported from web/src/utils/eventForm.ts.
///
/// The rules are the server's own (backend/packages/wagtail_events:
/// `recurrence.py`, `schedule.py`, `services.py`), and each message is kept
/// under the name the API gives the input, so one form shows both. The server
/// alone judges what is past or too far ahead.
///
/// Days are "2027-01-09" and are only ever counted on the calendar. Times are
/// "09:00", by the clock of the event's zone, never the phone's.
library;

import 'dart:convert' show jsonEncode;

import 'package:flutter/foundation.dart' show immutable, setEquals;

import '../models/event.dart';
import 'event_dates.dart';
import 'event_zones.dart';

enum EventPlace { inPerson, online }

@immutable
class EventFormState {
  const EventFormState({
    required this.title,
    required this.category,
    required this.allDay,
    required this.startDate,
    required this.startTime,
    required this.endDate,
    required this.endTime,
    required this.timezone,
    required this.repeats,
    required this.interval,
    required this.weekdays,
    required this.until,
    required this.place,
    required this.alsoOnline,
    required this.venueName,
    required this.address,
    required this.city,
    required this.region,
    required this.country,
    required this.onlineUrl,
    required this.description,
    required this.externalUrl,
  });

  final String title;

  /// A category's slug.
  final String category;
  final bool allDay;
  final String startDate;

  /// Kept while [allDay] is on, like every input that is switched away.
  final String startTime;

  /// For an all-day event, its last day.
  final String endDate;
  final String endTime;

  /// An IANA zone name, or empty until one is picked.
  final String timezone;
  final bool repeats;

  /// Every 1 or 2 weeks.
  final int interval;

  /// Monday is 0. In any order.
  final List<int> weekdays;
  final String until;
  final EventPlace place;

  /// An in-person event that has a join link as well: only staff can make one.
  final bool alsoOnline;
  final String venueName;
  final String address;
  final String city;
  final String region;
  final String country;
  final String onlineUrl;
  final String description;
  final String externalUrl;

  EventFormState copyWith({
    String? title,
    String? category,
    bool? allDay,
    String? startDate,
    String? startTime,
    String? endDate,
    String? endTime,
    String? timezone,
    bool? repeats,
    int? interval,
    List<int>? weekdays,
    String? until,
    EventPlace? place,
    bool? alsoOnline,
    String? venueName,
    String? address,
    String? city,
    String? region,
    String? country,
    String? onlineUrl,
    String? description,
    String? externalUrl,
  }) => EventFormState(
    title: title ?? this.title,
    category: category ?? this.category,
    allDay: allDay ?? this.allDay,
    startDate: startDate ?? this.startDate,
    startTime: startTime ?? this.startTime,
    endDate: endDate ?? this.endDate,
    endTime: endTime ?? this.endTime,
    timezone: timezone ?? this.timezone,
    repeats: repeats ?? this.repeats,
    interval: interval ?? this.interval,
    weekdays: weekdays ?? this.weekdays,
    until: until ?? this.until,
    place: place ?? this.place,
    alsoOnline: alsoOnline ?? this.alsoOnline,
    venueName: venueName ?? this.venueName,
    address: address ?? this.address,
    city: city ?? this.city,
    region: region ?? this.region,
    country: country ?? this.country,
    onlineUrl: onlineUrl ?? this.onlineUrl,
    description: description ?? this.description,
    externalUrl: externalUrl ?? this.externalUrl,
  );

  @override
  bool operator ==(Object other) =>
      other is EventFormState &&
      other._values == _values &&
      setEquals(other.weekdays.toSet(), weekdays.toSet());

  @override
  int get hashCode =>
      Object.hash(_values, Object.hashAllUnordered(weekdays.toSet()));

  /// Everything but [weekdays], whose order does not count.
  Record get _values => (
    title,
    category,
    allDay,
    startDate,
    startTime,
    endDate,
    endTime,
    timezone,
    repeats,
    interval,
    until,
    place,
    alsoOnline,
    venueName,
    address,
    city,
    region,
    country,
    onlineUrl,
    description,
    externalUrl,
  );
}

const _maxDays = 60;
const _dayMinutes = 24 * 60;
const _maxLink = 500;

final _day = RegExp(r'^[2-9]\d{3}-\d\d-\d\d$');
final _time = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');

/// A full date that is on the calendar.
bool isDay(String day) => _day.hasMatch(day) && addDays(day, 0) == day;

bool _isTime(String time) => _time.hasMatch(time);

int _daysBetween(String from, String to) =>
    utcDay(to).difference(utcDay(from)).inDays;

/// Monday is 0.
int _weekdayOf(String day) => utcDay(day).weekday - 1;

String _weekdayName(String day) => formatDay('EEEE', utcDay(day));

/// Of a time that [_isTime].
int _minutesOf(String time) =>
    int.parse(time.substring(0, 2)) * 60 + int.parse(time.substring(3));

/// [zone] is the phone's, or empty if it has none.
EventFormState emptyForm(DateTime now, String zone) {
  final today = dayOf(wallIn(zone, now) ?? now.toUtc().toIso8601String());
  final tomorrow = addDays(today, 1);
  return EventFormState(
    title: '',
    category: '',
    allDay: false,
    startDate: tomorrow,
    startTime: '09:00',
    endDate: tomorrow,
    endTime: '15:00',
    timezone: zone,
    repeats: false,
    interval: 1,
    weekdays: [_weekdayOf(tomorrow)],
    until: '',
    place: EventPlace.inPerson,
    alsoOnline: false,
    venueName: '',
    address: '',
    city: '',
    region: '',
    country: zoneCountry(zone) ?? '',
    onlineUrl: '',
    description: '',
    externalUrl: '',
  );
}

EventFormState fromEvent(EventDetail event) {
  final repeat = event.repeat;
  return EventFormState(
    title: event.title,
    category: event.category.slug,
    allDay: event.allDay,
    startDate: event.startDate,
    startTime: event.startTime ?? '09:00',
    endDate: event.endDate,
    endTime: event.endTime ?? '15:00',
    timezone: event.timezone,
    repeats: repeat != null,
    interval: repeat?.interval ?? 1,
    weekdays: repeat?.weekdays ?? [_weekdayOf(event.startDate)],
    until: repeat?.until ?? '',
    place: event.isOnline ? EventPlace.online : EventPlace.inPerson,
    alsoOnline: !event.isOnline && event.onlineUrl.isNotEmpty,
    venueName: event.venueName,
    address: event.address,
    city: event.city,
    region: event.region,
    country: event.country,
    onlineUrl: event.onlineUrl,
    description: event.description,
    externalUrl: event.externalUrl,
  );
}

final _scheme = RegExp(r'^[a-z][a-z\d+.-]*://', caseSensitive: false);

/// A web address as typed, "example.com" too, in the form the server takes.
String _webAddress(String typed) {
  final url = typed.trim();
  return url.isEmpty || _scheme.hasMatch(url) ? url : 'https://$url';
}

/// The join link as it is sent, empty where it does not apply.
String _joinLink(EventFormState form) =>
    form.place == EventPlace.online || form.alsoOnline
    ? _webAddress(form.onlineUrl)
    : '';

/// Every input of the event itself. What does not apply is sent empty, so an
/// edit clears it.
Map<String, Object?> toBody(EventFormState form) {
  String placed(String value) =>
      form.place == EventPlace.inPerson ? value.trim() : '';
  return {
    'title': form.title.trim(),
    'description': form.description.trim(),
    'category': form.category,
    'venue_name': placed(form.venueName),
    'address': placed(form.address),
    'city': placed(form.city),
    'region': placed(form.region),
    'country': placed(form.country),
    'online_url': _joinLink(form),
    'external_url': _webAddress(form.externalUrl),
    'timezone': form.timezone,
    'all_day': form.allDay,
    'start_date': form.startDate,
    'start_time': form.allDay ? null : form.startTime,
    'end_date': form.endDate,
    'end_time': form.allDay ? null : form.endTime,
    'repeat': form.repeats
        ? {
            'interval': form.interval,
            'weekdays': [...form.weekdays]..sort(),
            'until': form.until,
          }
        : null,
  };
}

/// What an edit sends: the values of [now] that are not those of [before], the
/// event as it was loaded. The server keeps the rest as it has it, which
/// someone else may have changed since: to send a value that the host left
/// alone would undo that, and tell everyone attending again. A repeat is one
/// value.
Map<String, Object?> changedBody(
  Map<String, Object?> before,
  Map<String, Object?> now,
) => {
  for (final MapEntry(:key, :value) in now.entries)
    if (jsonEncode(before[key]) != jsonEncode(value)) key: value,
};

final _schedule = RegExp(r'^(all_day|start_|end_|timezone|repeat)');

/// Whether [name] is an input that an event's dates come from.
bool isSchedule(String name) => _schedule.hasMatch(name);

/// Why an event's dates cannot be changed. The rest of it still can.
enum ScheduleLock { cancelled, over }

ScheduleLock? lockOf(EventDetail event) {
  if (event.status == EventStatus.cancelled) return ScheduleLock.cancelled;
  return event.upcomingDatesCount == 0 ? ScheduleLock.over : null;
}

/// The same day next year, which is the last a repeat can end on; Feb 28 for
/// Feb 29.
String yearAfter(String day) {
  final date = day.endsWith('-02-29') ? '-02-28' : day.substring(4);
  return '${int.parse(day.substring(0, 4)) + 1}$date';
}

/// What is wrong with the first date and its end, once both are filled in.
void _checkLength(EventFormState form, Map<String, String> wrong) {
  final days = _daysBetween(form.startDate, form.endDate);
  // An all-day event lasts to the midnight after its last day.
  final length = form.allDay
      ? (days + 1) * _dayMinutes
      : days * _dayMinutes +
            _minutesOf(form.endTime) -
            _minutesOf(form.startTime);
  if (length <= 0) {
    wrong[days == 0 ? 'end_time' : 'end_date'] = length == 0 && !form.allDay
        ? 'The end must be after the start.'
        : 'The end is before the start.';
  } else if (form.repeats && length > _dayMinutes) {
    wrong['end_date'] =
        'Each date of a repeating event can last up to 24 hours.';
  } else if (length > _maxDays * _dayMinutes) {
    wrong['end_date'] = 'An event can last up to $_maxDays days.';
  }
}

void _checkRepeat(EventFormState form, Map<String, String> wrong) {
  final EventFormState(startDate: first, :until, :weekdays) = form;
  final known = isDay(first);
  if (weekdays.isEmpty) {
    wrong['repeat.weekdays'] = 'Pick at least one day.';
  } else if (known && !weekdays.contains(_weekdayOf(first))) {
    wrong['start_date'] =
        'This is a ${_weekdayName(first)}, which isn’t one of the repeat days.';
  }
  if (!isDay(until)) {
    wrong['repeat.until'] = 'Pick the last date.';
  } else if (known && until.compareTo(first) < 0) {
    wrong['repeat.until'] = 'The last date is before the first.';
  } else if (known && until.compareTo(yearAfter(first)) > 0) {
    wrong['repeat.until'] = 'An event can repeat for up to 12 months.';
  }
}

void _checkPlace(EventFormState form, Map<String, String> wrong) {
  final link = _joinLink(form);
  if (form.place == EventPlace.inPerson) {
    if (form.venueName.trim().isEmpty && link.isEmpty) {
      wrong['venue_name'] = 'Say where it takes place.';
    }
    if (form.city.trim().isEmpty) wrong['city'] = 'Add the city.';
    if (form.country.isEmpty) {
      wrong['country'] = 'Pick a country.';
    } else if (form.region.isEmpty) {
      wrong['region'] = 'Pick a province or state.';
    }
  } else if (link.isEmpty) {
    wrong['online_url'] = 'Add the link people join with.';
  }
  final problem = _linkProblem(link);
  if (problem != null) wrong['online_url'] = problem;
}

/// An http(s) address with a host, no sign-in details and no spaces. Written
/// out, since [Uri] escapes what a browser and the server refuse.
final _link = RegExp(
  r'^https?://'
  r'(?:[^\s/\\?#@:%<>\[\]^|]+|\[[\da-f:.]+\])'
  r'(?::(\d{1,5}))?'
  r'(?:[/?#]\S*)?$',
  caseSensitive: false,
);

/// What is wrong with a link as it is sent, https:// included.
String? _linkProblem(String link) {
  if (link.isEmpty) return null;
  final match = _link.firstMatch(link);
  if (match == null ||
      int.parse(match[1] ?? '0') > 65535 ||
      Uri.tryParse(link) == null) {
    return 'Check this link. It should look like https://example.com.';
  }
  // As the server counts: an emoji is one character, not two.
  return link.runes.length > _maxLink
      ? 'This link is too long. Use one of up to $_maxLink characters.'
      : null;
}

/// The message for each input that is wrong, by the API's name for it.
Map<String, String> check(EventFormState form) {
  final wrong = <String, String>{};
  if (form.title.trim().isEmpty) wrong['title'] = 'Give your event a name.';
  if (form.category.isEmpty) wrong['category'] = 'Pick a category.';

  final moments = <String, String>{
    if (!isDay(form.startDate)) 'start_date': 'Pick a date.',
    if (!form.allDay && !_isTime(form.startTime))
      'start_time': 'Pick a start time.',
    if (!isDay(form.endDate)) 'end_date': 'Pick a date.',
    if (!form.allDay && !_isTime(form.endTime)) 'end_time': 'Pick an end time.',
  };
  wrong.addAll(moments);
  if (moments.isEmpty) _checkLength(form, wrong);
  if (form.timezone.isEmpty) wrong['timezone'] = 'Pick a time zone.';
  if (form.repeats) _checkRepeat(form, wrong);

  _checkPlace(form, wrong);
  final website = _linkProblem(_webAddress(form.externalUrl));
  if (website != null) wrong['external_url'] = website;
  return wrong;
}

/// The inputs now on the form, in its order. An error on any other has no place
/// there.
List<String> shownFields(EventFormState form) {
  final times = !form.allDay;
  final here = form.place == EventPlace.inPerson;
  return [
    'title',
    'category',
    'all_day',
    'start_date',
    if (times) 'start_time',
    'end_date',
    if (times) 'end_time',
    'timezone',
    if (form.repeats) ...['repeat.interval', 'repeat.weekdays', 'repeat.until'],
    if (here) ...['venue_name', 'address', 'city', 'region', 'country'],
    if (!here || form.alsoOnline) 'online_url',
    'description',
    'external_url',
  ];
}

/// The dates of the repeat, in order: weeks are counted from the first date's
/// own.
List<String> _repeatDates(EventFormState form) {
  final EventFormState(startDate: first, :until) = form;
  final weekdays = [...form.weekdays]..sort();
  final dates = <String>[];
  var week = addDays(first, -_weekdayOf(first));
  while (week.compareTo(until) <= 0) {
    for (final weekday in weekdays) {
      final day = addDays(week, weekday);
      if (first.compareTo(day) <= 0 && day.compareTo(until) <= 0) {
        dates.add(day);
      }
    }
    week = addDays(week, 7 * form.interval);
  }
  return dates;
}

/// "18 Saturdays, from Jan 9 to May 8"; empty while the rule is missing or
/// wrong.
String repeatPreview(EventFormState form) {
  // An interval of 0, as a missing one is read, would never reach the end.
  if (!form.repeats || form.interval < 1 || !isDay(form.startDate)) return '';
  final wrong = <String, String>{};
  _checkRepeat(form, wrong);
  if (wrong.isNotEmpty) return '';

  final dates = _repeatDates(form);
  final first = dates.first;
  final last = dates.last;
  final sameYear = first.substring(0, 4) == last.substring(0, 4);
  String day(String key) =>
      formatDay(sameYear ? 'MMM d' : 'MMM d, y', utcDay(key));
  final weekday = _weekdayName(first);
  if (dates.length == 1) return '1 $weekday, ${day(first)}';
  final what = form.weekdays.length == 1 ? '${weekday}s' : 'dates';
  return '${dates.length} $what, from ${day(first)} to ${day(last)}';
}

/// The first date changed to [day]. The end keeps its distance and a repeat on
/// the old day's weekday alone goes with it. [last] is the last full first
/// date: the one before may be empty.
EventFormState moveStart(EventFormState form, String day, String last) {
  if (!isDay(day)) return form.copyWith(startDate: day);
  final known = isDay(last);
  final follows =
      known &&
      form.weekdays.length == 1 &&
      form.weekdays.single == _weekdayOf(last);
  return form.copyWith(
    startDate: day,
    endDate: known && isDay(form.endDate)
        ? addDays(day, _daysBetween(last, form.endDate))
        : null,
    weekdays: follows ? [_weekdayOf(day)] : null,
  );
}

/// The form with its repeat turned off. The event becomes its first date alone,
/// and a series that has begun has that behind it: kept as it is, it would take
/// every date to come off the calendar. So [next], the next date on, becomes
/// the first, at the times it has. [saved] is the form as the event was loaded:
/// what the host has changed since stays.
EventFormState stopRepeat(
  EventFormState form,
  EventFormState saved,
  EventDateRow? next,
) {
  final off = form.copyWith(repeats: false);
  if (next == null || form.startDate != saved.startDate) return off;
  final start = dayOf(next.localStart);
  final same =
      form.allDay == saved.allDay &&
      form.startTime == saved.startTime &&
      form.endDate == saved.endDate &&
      form.endTime == saved.endTime;
  if (!same) {
    return moveStart(
      off,
      start,
      form.startDate,
    ).copyWith(weekdays: form.weekdays);
  }
  final end = dayOf(next.localEnd);
  if (form.allDay) {
    return off.copyWith(startDate: start, endDate: addDays(end, -1));
  }
  return off.copyWith(
    startDate: start,
    startTime: clockOf(next.localStart),
    endDate: end,
    endTime: clockOf(next.localEnd),
  );
}
