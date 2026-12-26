/// What cancelling reaches, in words. How many are told is known for the whole
/// event only, and only to its host: staff who attend are in the number, but
/// are not told of what they did themselves. Ported from
/// web/src/components/events/hostActionText.ts.
library;

import '../models/event.dart';
import 'event_errors.dart' show HostAct;

const CancelScope _unknown = (dates: 1, people: 0);

String _allDates(int dates) =>
    dates == 2 ? 'Both upcoming dates' : 'All $dates upcoming dates';

/// For the question before the whole event is cancelled. Staff looking after
/// someone else's event are not its host.
String cancelText(EventDetail event, {required bool isHost}) {
  final (:dates, :people) = event.cancelScope ?? _unknown;
  final what = dates > 1
      ? '${_allDates(dates)} are cancelled'
      : event.repeat != null
      ? 'Its one upcoming date is cancelled'
      : '';
  final String text;
  if (isHost && people == 0) {
    text =
        '${what.isEmpty ? '' : '$what. '}Nobody else is attending yet, so '
        'there’s no one to tell.';
  } else {
    final who = !isHost
        ? 'anyone attending is'
        : people == 1
        ? 'the 1 person attending is'
        : 'the $people people attending are';
    final told = '$who told by push and email.';
    text = what.isEmpty
        ? '${told[0].toUpperCase()}${told.substring(1)}'
        : '$what, and $told';
  }
  return '$text The page stays up, marked as cancelled.';
}

/// The same in short, for the choice between one date and all of a repeating
/// event.
String cancelHint(EventDetail event, {required bool isHost}) {
  final (:dates, :people) = event.cancelScope ?? _unknown;
  final all = dates > 1 ? _allDates(dates) : 'Its one upcoming date';
  if (!isHost) return '$all. Anyone attending is told.';
  if (people == 0) return '$all. Nobody else is attending yet.';
  return '$all, $people ${people == 1 ? 'person' : 'people'} attending';
}

/// What becomes of the other dates when only one is cancelled.
String othersText(EventDetail event) => (event.cancelScope?.dates ?? 0) > 1
    ? 'The other dates stay on.'
    : 'No other date is on.';

/// What is said once [row], or the whole event, is cancelled or back on, going
/// by [event] as it now is. [unchecked] is a date of it that no answer had: it
/// most likely is as shown.
String outcomeText(
  EventDetail event,
  HostAct act,
  EventDateRow? row, {
  EventDateRow? unchecked,
  required String Function(EventDateRow row) dayOf,
}) {
  if (act == HostAct.cancel) {
    // Staff may have cancelled all of it meanwhile.
    final isDate = row != null && event.status == EventStatus.live;
    return '${isDate ? dayOf(row) : event.title} is cancelled.';
  }
  if (row != null) {
    final back = '${dayOf(row)} is back on.';
    return unchecked == null ? back : '$back Pull down to check its times.';
  }
  final back = '${event.title} is back on.';
  if (event.nextDate == null) {
    return '$back Its dates were cancelled on their own, so none is on yet.';
  }
  final told = event.upcomingDates.where((one) => one.uuid != unchecked?.uuid);
  final others = told.any((one) => one.cancelled)
      ? ' Dates cancelled on their own are still off.'
      // Those not listed may be off as well.
      : event.upcomingDatesCount > told.length
      ? ' Any dates cancelled on their own stay off.'
      : '';
  final doubt = unchecked == null
      ? ''
      : ' We couldn’t check ${dayOf(unchecked)}. Pull down to see if it’s back '
            'on.';
  return '$back$others$doubt';
}
