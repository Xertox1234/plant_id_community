/// What a failed events request says to the member who made it.
library;

import '../models/event.dart';
import '../services/events_api.dart';

String eventErrorText(Object error) {
  if (error is! EventFailure) return 'Something went wrong. Try again.';
  if (error.status == 401) return 'Your session has ended. Sign in again.';
  if (error.code == 'daily_limit') {
    return 'You’ve published as many events as you can in 24 hours. Try again '
        'later.';
  }
  return error.message;
}

/// What a failed publish says, where the host could lose a filled-in form or
/// list the event twice.
String publishErrorText(Object error) {
  if (error is EventFailure) {
    if (error.isUnconfirmed) {
      final check = error.kind == FailureKind.offline
          ? 'Check your connection, then publish'
          : 'Publish';
      return 'We couldn’t confirm that your event was published. It may '
          'already be live. $check again before you change anything, and it '
          'won’t be listed twice.';
    }
    if (error.status == 403) {
      return 'You can’t publish events right now. Hosting comes with a premium '
          'account.';
    }
  }
  return eventErrorText(error);
}

/// What a failed edit says, of an event or of one of its dates.
String saveErrorText(Object error) {
  if (error is EventFailure) {
    if (error.kind == FailureKind.gone) {
      return 'This event has been removed, so your changes can’t be saved.';
    }
    if (error.isUnconfirmed) {
      final again = error.kind == FailureKind.offline
          ? 'Check your connection, then save'
          : 'Save';
      return 'We couldn’t confirm that your changes were saved. $again again.';
    }
    if (error.status == 403) return 'You can’t edit this event any more.';
  }
  return eventErrorText(error);
}

/// Whether the member may not change the event, or not any more.
bool isForbidden(Object error) => error is EventFailure && error.status == 403;

/// What a refusal to cancel or put back on says when it surely did nothing and
/// can be tried again on the event as the page shows it. Null when the event
/// has to be loaded again: it may have happened, or the page is out of date.
String? hostActionErrorText(Object error) {
  if (error is EventFailure &&
      (error.kind == FailureKind.gone ||
          error.isUnconfirmed ||
          error.status == 409 ||
          isForbidden(error))) {
    return null;
  }
  return eventErrorText(error);
}

enum HostAct { cancel, restore }

/// Why [what], a day or the event, could not be cancelled or put back on.
String hostActionRefusal(Object error, HostAct act, String what) {
  if (isForbidden(error)) return 'You can’t manage this event any more.';
  final so = act == HostAct.cancel
      ? 'so it can’t be cancelled.'
      : 'so it can’t come back on.';
  return switch (error is EventFailure ? error.code : null) {
    'date_over' || 'event_over' => '$what is over, $so',
    'not_in_schedule' => '$what is no longer in the schedule, $so',
    'event_cancelled' =>
      'The whole event is cancelled. Put the event back on first.',
    _ => eventErrorText(error),
  };
}

const _tooManyThreads =
    'You’ve started several threads in the last hour, so try this one later.';

/// After whose description it is.
const _tooLong =
    'description is too long for a forum post, so shorten it first.';

/// Why a new event has no thread although one was asked for, by its [code].
String threadFailureText(String code) {
  final why = switch (code) {
    'rate_limited' => _tooManyThreads,
    'too_long' => 'Its $_tooLong',
    _ => 'Something went wrong with the thread, so try it again.',
  };
  return 'Your event is live. $why';
}

/// Why the forum picked for a thread cannot take it, if that is what went wrong.
String? threadForumError(Object error) => error is EventFailure
    ? error.fields['forum'] ?? (error.code == 'failed' ? error.message : null)
    : null;

/// What a failure to start a thread says when it can be tried again. Null when
/// the page is out of date, as for [hostActionErrorText].
String? threadErrorText(Object error) {
  if (error is EventFailure) {
    if (error.isUnconfirmed) {
      final again = error.kind == FailureKind.offline
          ? 'Check your connection, then try'
          : 'Try';
      return 'We couldn’t confirm that the thread was created. $again again.';
    }
    if (error.kind == FailureKind.rateLimited) return _tooManyThreads;
    // The only thing the forum refuses a description for is its size.
    if (error.fields.containsKey('non_field_errors')) {
      return 'Your event’s $_tooLong';
    }
  }
  return hostActionErrorText(error);
}

/// Why the event can have no thread, for an error without a [threadErrorText].
String threadRefusal(Object error) {
  if (isForbidden(error)) return 'You can’t manage this event any more.';
  if (error is EventFailure && error.kind == FailureKind.gone) {
    return 'This event isn’t available any more.';
  }
  return _noThread(isOver: error is EventFailure && error.code == 'event_over');
}

String _noThread({required bool isOver}) =>
    'This event is ${isOver ? 'over' : 'cancelled'}, so it can’t get a forum '
    'thread.';

/// The same, for an event whose host is shown neither a thread nor a way to
/// start one. Null for someone who does not run it.
String? noThreadReason(EventDetail event) {
  if (event.status == EventStatus.cancelled) return _noThread(isOver: false);
  // Counts cancelled dates too, as the API does before it refuses.
  if (event.upcomingDatesCount == 0) return _noThread(isOver: true);
  return event.canEdit
      ? 'This event already has a thread, in a forum you can’t see.'
      : null;
}
