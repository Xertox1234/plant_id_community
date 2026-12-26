/// What the event form says about itself: how much is wrong, what leaving costs
/// and why its dates are closed. Ported from
/// web/src/components/events/EventForm.tsx and EditEventPage.tsx.
library;

import '../models/event.dart';
import 'event_form.dart';

const _numbers = [
  'One',
  'Two',
  'Three',
  'Four',
  'Five',
  'Six',
  'Seven',
  'Eight',
  'Nine',
  'Ten',
];

/// "Three things need fixing before this can go live."
String countText(int count, {required bool isEdit}) {
  final number = count <= _numbers.length ? _numbers[count - 1] : '$count';
  final things = count == 1 ? 'thing needs' : 'things need';
  final before = isEdit ? 'you can save' : 'this can go live';
  return '$number $things fixing before $before.';
}

/// "Online url: Check this value.", for an input that is not on the form.
String unshownText(String name, String message) {
  if (name == 'non_field_errors') return message;
  final words = name.replaceAll(RegExp('[._]'), ' ');
  return '${words[0].toUpperCase()}${words.substring(1)}: $message';
}

/// What someone leaving is asked. [isUnsure]: it may have gone through, but
/// nothing said so.
({String title, String message}) leaveText({
  required bool isEdit,
  required bool isSending,
  required bool isUnsure,
}) {
  final String message;
  if (isSending) {
    message = isEdit
        ? 'Your changes are still being saved, and they may go through after '
              'you leave.'
        : 'Your event is still being published, and it may go live after you '
              'leave.';
  } else if (isUnsure) {
    message = isEdit
        ? 'We couldn’t confirm that your changes were saved, and some may '
              'already show on the event. What you’ve changed here since will '
              'be lost.'
        : 'We couldn’t confirm that your event was published, and it may '
              'already be live. What you’ve filled in here will be lost.';
  } else {
    message = isEdit
        ? 'What you’ve changed won’t be saved.'
        : 'What you’ve filled in will be lost.';
  }
  return (
    title: isSending || isUnsure
        ? 'Leave this page?'
        : 'Leave without ${isEdit ? 'saving' : 'publishing'}?',
    message: message,
  );
}

/// What a change to [event] will do.
String editIntro(EventDetail event, ScheduleLock? lock) {
  const told = 'If the time or place changes, anyone attending is told.';
  return switch (lock) {
    ScheduleLock.over => 'This event is over. Your changes show on its page.',
    ScheduleLock.cancelled =>
      'This event is cancelled. Your changes show on its page, and it stays '
          'cancelled.',
    null when event.repeat != null =>
      'Changes apply to all upcoming dates. $told',
    null => told,
  };
}

String lockText(ScheduleLock lock) => switch (lock) {
  ScheduleLock.cancelled => 'Put the event back on to change its dates.',
  ScheduleLock.over => 'This event is over, so its dates can’t change.',
};

/// The same, found out only when the edit was refused. [hasMore]: the host has
/// changed other things too.
String lockedSinceText(ScheduleLock lock, {required bool hasMore}) {
  final what = switch (lock) {
    ScheduleLock.cancelled => 'was cancelled',
    ScheduleLock.over => 'ended',
  };
  final then = hasMore
      ? 'Your other changes are still here: save again to keep them.'
      : 'They’re back as they were.';
  return 'This event $what while you were editing, so its dates can’t change. '
      '$then';
}
