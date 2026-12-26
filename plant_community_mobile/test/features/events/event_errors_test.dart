import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/event_errors.dart';

EventFailure _refused(int status, {String? code, String message = 'x'}) =>
    EventFailure(FailureKind.refused, message, status: status, code: code);

const _offline = EventFailure(FailureKind.offline, 'Check your connection.');
const _server = EventFailure(FailureKind.server, 'x', status: 500);
const _gone = EventFailure(
  FailureKind.gone,
  "This event isn't available.",
  status: 404,
);
const _ended = 'Your session has ended. Sign in again.';

void main() {
  test('says_what_the_server_said', () {
    expect(eventErrorText(_refused(409, message: 'Too late.')), 'Too late.');
    expect(eventErrorText(_gone), "This event isn't available.");
    expect(eventErrorText(StateError('x')), 'Something went wrong. Try again.');
    expect(
      eventErrorText(_refused(429, code: 'daily_limit')),
      contains('in 24 hours'),
    );
  });

  test('an_ended_session_reads_the_same_everywhere', () {
    final error = _refused(401, message: 'Your session has expired.');
    expect(eventErrorText(error), _ended);
    expect(publishErrorText(error), _ended);
    expect(saveErrorText(error), _ended);
    expect(hostActionErrorText(error), _ended);
  });

  test('a_lost_publish_may_be_live', () {
    expect(
      publishErrorText(_offline),
      'We couldn’t confirm that your event was published. It may already be '
      'live. Check your connection, then publish again before you change '
      'anything, and it won’t be listed twice.',
    );
    expect(
      publishErrorText(_server),
      contains('may already be live. Publish again before'),
    );
    expect(publishErrorText(_refused(403)), contains('premium account'));
    expect(publishErrorText(_refused(400, message: 'No.')), 'No.');
  });

  test('says_why_an_edit_was_not_saved', () {
    expect(saveErrorText(_gone), contains('has been removed'));
    expect(
      saveErrorText(_offline),
      contains('Check your connection, then save'),
    );
    expect(saveErrorText(_server), contains('Save again.'));
    expect(saveErrorText(_refused(403)), 'You can’t edit this event any more.');
    expect(saveErrorText(_refused(409, message: 'Started.')), 'Started.');
  });

  test('a_host_action_that_may_have_happened_says_nothing_yet', () {
    for (final error in [
      _gone,
      _offline,
      _server,
      _refused(409),
      _refused(403),
    ]) {
      expect(hostActionErrorText(error), isNull, reason: '${error.status}');
    }
    expect(hostActionErrorText(_refused(400, message: 'No.')), 'No.');
    expect(isForbidden(_refused(403)), isTrue);
    expect(isForbidden(_refused(409)), isFalse);
  });

  test('a_failed_thread_never_reads_as_a_failed_event', () {
    String text(String code) => threadFailureText(code);
    expect(
      text('failed'),
      'Your event is live. Something went wrong with the thread, so try it '
      'again.',
    );
    expect(
      text('rate_limited'),
      'Your event is live. You’ve started several threads in the last hour, so '
      'try this one later.',
    );
    expect(
      text('too_long'),
      'Your event is live. Its description is too long for a forum post, so '
      'shorten it first.',
    );
  });

  test('says_why_a_thread_was_not_started', () {
    EventFailure fields(Map<String, String> fields) =>
        EventFailure(FailureKind.refused, 'x', status: 400, fields: fields);
    expect(
      threadForumError(fields({'forum': 'Pick another.'})),
      'Pick another.',
    );
    expect(
      threadForumError(_refused(409, code: 'failed', message: 'Not there.')),
      'Not there.',
    );
    expect(threadForumError(_refused(409, code: 'not_live')), isNull);
    expect(threadForumError(StateError('x')), isNull);

    expect(
      threadErrorText(_offline),
      'We couldn’t confirm that the thread was created. Check your connection, '
      'then try again.',
    );
    expect(threadErrorText(_server), endsWith('was created. Try again.'));
    expect(
      threadErrorText(
        const EventFailure(FailureKind.rateLimited, 'x', status: 429),
      ),
      startsWith('You’ve started several threads'),
    );
    expect(
      threadErrorText(fields({'non_field_errors': 'x'})),
      'Your event’s description is too long for a forum post, so shorten it '
      'first.',
    );
    expect(threadErrorText(_refused(409, code: 'not_live')), isNull);
    expect(threadErrorText(_gone), isNull);

    expect(threadRefusal(_gone), 'This event isn’t available any more.');
    expect(
      threadRefusal(_refused(403)),
      'You can’t manage this event any more.',
    );
    expect(
      threadRefusal(_refused(409, code: 'event_over')),
      'This event is over, so it can’t get a forum thread.',
    );
    expect(
      threadRefusal(_refused(409, code: 'not_live')),
      'This event is cancelled, so it can’t get a forum thread.',
    );
  });

  test('says_why_a_date_cannot_come_back', () {
    String say(EventFailure error, [HostAct act = HostAct.restore]) =>
        hostActionRefusal(error, act, 'Saturday');

    expect(
      say(_refused(409, code: 'date_over'), HostAct.cancel),
      'Saturday is over, so it can’t be cancelled.',
    );
    expect(
      say(_refused(409, code: 'event_over')),
      'Saturday is over, so it can’t come back on.',
    );
    expect(
      say(_refused(409, code: 'not_in_schedule')),
      'Saturday is no longer in the schedule, so it can’t come back on.',
    );
    expect(
      say(_refused(409, code: 'event_cancelled')),
      'The whole event is cancelled. Put the event back on first.',
    );
    expect(say(_refused(403)), 'You can’t manage this event any more.');
    expect(say(_refused(409, message: 'Other.')), 'Other.');
  });
}
