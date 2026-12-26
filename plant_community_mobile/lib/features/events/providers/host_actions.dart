/// What the host does to an event from its page: cancels it or one of its
/// dates, puts either back on, changes one date, and starts its forum thread.
/// Ported from web/src/hooks/useHostActions.ts, HostBar.tsx and
/// StartThreadDialog.tsx.
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../models/event.dart';
import '../services/events_api.dart';
import '../utils/event_dates.dart';
import '../utils/event_errors.dart';
import '../utils/event_rows.dart';
import '../utils/events_clock.dart';
import '../utils/host_text.dart';
import '../utils/viewer_zone.dart';
import 'events_providers.dart';
import 'thread_forum.dart';

part 'host_actions.g.dart';

/// [row] is the date it is about, or null for the whole event.
typedef HostAction = ({HostAct act, EventDateRow? row});

/// What became of the last action. A new one each time, so that the same words
/// are heard again.
@immutable
class HostSaid {
  const HostSaid(this.text);

  final String text;
}

/// Why a thread was not started, for its sheet to say. [isForum]: about the
/// forum picked.
typedef ThreadTrouble = ({String text, bool isForum});

/// An event with the dates that matter to an action, as far as they are known.
/// [event] is null if nothing tells what became of the date acted on.
typedef _Known = ({EventDetail? event, EventDateRow? unchecked});

/// [viewer]'s actions on an event from one [page] of it and the sheets over
/// that. Its state is what the page has to say: another open page of the event
/// follows the change but does not tell it too.
@riverpod
class HostActions extends _$HostActions {
  /// Per date, what was sent and may have been saved although nothing said so.
  final Map<String, Map<String, Object?>> _unanswered = {};

  /// Per date, what was sent last, whatever came of it.
  final Map<String, Map<String, Object?>> _lastSent = {};

  @override
  HostSaid? build(String slug, String? viewer, Object page) => null;

  /// For when something newer is asked or said.
  void clear() {
    if (ref.mounted) state = null;
  }

  /// Does [action] and tells the page how it went. It answers with what the
  /// sheet has to say instead, if it can be tried again. [shown] is the date on
  /// the page, which stays on it. Never throws.
  Future<String?> run(HostAction action, {required EventDateRow? shown}) async {
    final (:act, :row) = action;
    // The answer is for the list too, after the page has closed.
    final link = ref.keepAlive();
    final changes = ref.read(eventChangesProvider.notifier);
    final asked = row?.uuid ?? shown?.uuid;
    var mark = changes.mark();
    try {
      EventDetail? now;
      Object? error;
      try {
        now = await _send(action);
      } catch (e) {
        final text = hostActionErrorText(e);
        if (text != null) return text;
        // It may have happened, or someone else was first: the event knows.
        error = e;
        mark = changes.mark();
        now = await _read(asked, changes);
      }
      if (!changes.isFor(viewer)) return null;
      if (error != null && isForbidden(error)) {
        final latest = now == null
            ? null
            : await eventAfterWrite(
                now,
                changes,
                mark,
                () => _read(asked, changes),
              );
        if (!changes.isFor(viewer)) return null;
        if (latest != null) changes.add(EventReplaced(latest));
        _say(hostActionRefusal(error, act, ''));
        return null;
      }

      EventDateRow? unchecked;
      Future<EventDetail?> withDates(
        EventDetail? now, {
        required bool hasFailed,
      }) async {
        if (now == null) return null;
        final known = await _withDates(
          now,
          action,
          shown,
          changes,
          hasFailed: hasFailed,
        );
        if (known.event != null) unchecked = known.unchecked;
        return known.event;
      }

      final answer = await withDates(now, hasFailed: error != null);
      if (!changes.isFor(viewer)) return null;
      if (answer == null) {
        final state = act == HostAct.cancel ? 'cancelled' : 'back on';
        return 'We couldn’t confirm that it’s $state. Check your connection, '
            'then try again.';
      }
      // A reread has to tell of the date by itself, as after a failure.
      final event = await eventAfterWrite(
        answer,
        changes,
        mark,
        () async => withDates(await _read(asked, changes), hasFailed: true),
      );
      // Without an event it is gone, as its page says.
      if (event == null || !changes.isFor(viewer)) return null;
      for (final uuid in {?row?.uuid, ?shown?.uuid}) {
        if (findDate(event, uuid) == null) {
          changes.add(DateRemoved(slug: slug, date: uuid));
        }
      }
      changes.add(EventReplaced(event));

      final isOff = row == null
          ? event.status == EventStatus.cancelled
          : findDate(event, row.uuid)?.cancelled;
      final what = row == null ? 'This event' : _day(row, event);
      if (isOff == null) {
        _say('$what was taken off.');
        return null;
      }
      final became = isOff ? HostAct.cancel : HostAct.restore;
      // Whoever did it. One that was done and then undone is told as it is now.
      if (became == act || error == null) {
        _say(
          outcomeText(
            event,
            became,
            row,
            unchecked: unchecked,
            dayOf: (row) => _day(row, event),
          ),
        );
        return null;
      }
      if (error is EventFailure && error.isUnconfirmed) {
        final still = act == HostAct.cancel ? 'still on' : 'still cancelled';
        return 'That didn’t go through, so it’s $still. Try again.';
      }
      _say(hostActionRefusal(error, act, what));
      return null;
    } on EventFailure {
      // The event is gone, as its page says.
      return null;
    } catch (error) {
      return eventErrorText(error);
    } finally {
      link.close();
    }
  }

  Future<EventDetail> _send(HostAction action) {
    final api = ref.read(eventsApiProvider);
    return switch (action) {
      (act: HostAct.cancel, row: null) => api.cancel(slug),
      (act: HostAct.cancel, :final row?) => api.cancelDate(slug, row.uuid),
      (act: HostAct.restore, row: null) => api.restore(slug),
      (act: HostAct.restore, :final row?) => api.restoreDate(slug, row.uuid),
    };
  }

  /// The event with [date], straight from the server: what its page adds to an
  /// answer is from before the action. Null if that cannot be told; it throws if
  /// the event is gone, once its page has been told.
  Future<EventDetail?> _read(String? date, EventChanges changes) async {
    try {
      final api = ref.read(eventsApiProvider);
      return await fetchEvent(api, changes, slug, viewer, date: date);
    } catch (e) {
      if (e is EventFailure && e.kind == FailureKind.gone) rethrow;
      return null;
    }
  }

  /// Reads the event again, with [date], and has its pages and the lists show
  /// it. Null if that cannot be told, or is for another viewer by now; it throws
  /// if the event is gone.
  Future<EventDetail?> _reload(String date) async {
    final link = ref.keepAlive();
    final changes = ref.read(eventChangesProvider.notifier);
    try {
      final mark = changes.mark();
      final fresh = await _read(date, changes);
      if (fresh == null) return null;
      final event = await eventAfterWrite(
        fresh,
        changes,
        mark,
        () => _read(date, changes),
      );
      if (event == null || !changes.isFor(viewer)) return null;
      final row = findDate(event, date);
      changes
        // The lists take no times and no note from a whole event.
        ..add(
          row == null
              ? DateRemoved(slug: slug, date: date)
              : DateSaved(slug: slug, row: row),
        )
        ..add(EventReplaced(event));
      return event;
    } finally {
      link.close();
    }
  }

  /// An answer lists only some dates: this gives one with the date acted on and
  /// the one [shown]. A date is left out only if an answer that was asked for it
  /// lacks it.
  Future<_Known> _withDates(
    EventDetail now,
    HostAction action,
    EventDateRow? shown,
    EventChanges changes, {
    required bool hasFailed,
  }) async {
    final (:act, :row) = action;
    final wanted = [
      ?row,
      if (shown != null && shown.uuid != row?.uuid) shown,
    ].where((one) => findDate(now, one.uuid) == null).toList();
    if (wanted.isEmpty) return (event: now, unchecked: null);

    final asked = wanted.first.uuid;
    final found = await _read(asked, changes);
    final time = ref.read(eventsClockProvider)();
    var known = found ?? now;
    EventDateRow? unchecked;
    for (final one in wanted) {
      if (findDate(known, one.uuid) != null) continue;
      if (found != null && one.uuid == asked) continue;
      final isActedOn = one.uuid == row?.uuid;
      final isPast = !isActedOn && isOver(known, one, time);
      var as = one;
      if (known.status == EventStatus.cancelled) {
        as = one.copyWith(
          cancelled: one.cancelled || !isPast,
          canRestore: false,
        );
      } else if (isActedOn && hasFailed) {
        return (event: null, unchecked: null);
      } else if (isActedOn) {
        final isOff = act == HostAct.cancel;
        as = one.copyWith(cancelled: isOff, canRestore: isOff);
        if (!isOff) unchecked = as;
      } else if (row == null &&
          act == HostAct.restore &&
          !isPast &&
          known.nextDate != null) {
        // It most likely came back with its event.
        as = unchecked = one.copyWith(cancelled: false);
      }
      known = withDate(known, as, over: isPast);
    }
    return (event: known, unchecked: unchecked);
  }

  /// What an earlier [saveDate] of the date sent and got no answer to. The date
  /// may have it by now, so it has to be sent again, even if it was put back.
  Map<String, Object?> unansweredOf(String date) =>
      _unanswered[date] ?? const {};

  /// Changes what [body] has of the date [row], and tells the page. It throws
  /// what the sheet has to say.
  Future<void> saveDate(EventDateRow row, Map<String, Object?> body) async {
    final uuid = row.uuid;
    _lastSent[uuid] = body;
    final link = ref.keepAlive();
    final changes = ref.read(eventChangesProvider.notifier);
    try {
      final saved = await ref
          .read(eventsApiProvider)
          .updateDate(slug, uuid, body);
      _unanswered.remove(uuid);
      if (!changes.isFor(viewer)) return;
      changes.add(DateSaved(slug: slug, row: saved));
      _saySaved(saved, ref.read(eventDetailProvider(slug, viewer)).value);
    } on EventFailure catch (e) {
      if (!changes.isFor(viewer)) return;
      if (e.isUnconfirmed) {
        _unanswered[uuid] = {...unansweredOf(uuid), ...body};
      }
      // The date, or what the viewer may do, is not as the page shows it.
      if (e.status == 409 || isForbidden(e)) _reload(uuid).ignore();
      if (e.kind != FailureKind.gone) rethrow;
      _unanswered.remove(uuid);
      try {
        await _reload(uuid);
      } on EventFailure {
        // The event is gone too, as its page says.
        return;
      }
      if (!changes.isFor(viewer)) return;
      changes.add(DateRemoved(slug: slug, date: uuid));
      _say('That date was taken off, so nothing was saved.');
    } finally {
      link.close();
    }
  }

  /// For when the sheet of [saveDate] closes. If something went unanswered the
  /// event is read again, and the page told if it was saved after all: not if
  /// something else was sent since, and refused. Without that answer either, it
  /// goes again next time.
  Future<void> leaveDate(String date) async {
    final left = _unanswered[date];
    if (left == null || !ref.mounted) return;
    final EventDetail? event;
    try {
      event = await _reload(date);
    } on EventFailure {
      return;
    }
    // Or it was sent again meanwhile, which has its own answer.
    if (event == null || !identical(_unanswered[date], left)) return;
    _unanswered.remove(date);
    final row = findDate(event, date);
    if (row == null) return;
    final saved = {
      'start_time': clockOf(row.localStart),
      'end_time': clockOf(row.localEnd),
      'note': row.note,
    };
    final sent = {...left, ...?_lastSent[date]};
    if (sent.entries.every((one) => saved[one.key] == one.value)) {
      _saySaved(row, event);
    }
  }

  /// Starts the event's thread in [forum], a forum's slug. The page shows it, or
  /// says why there can be none. It answers with what the sheet has to say
  /// instead, if it can be tried again. Never throws.
  Future<ThreadTrouble?> startThread(String forum) async {
    // The answer is for the event's other pages too, after this one has closed.
    final link = ref.keepAlive();
    final changes = ref.read(eventChangesProvider.notifier);
    try {
      final now = await ref.read(eventsApiProvider).startThread(slug, forum);
      if (!changes.isFor(viewer)) return null;
      // The rest of the event is not taken in: an answer lists only some dates.
      changes.add(ThreadStarted(slug: slug, discussion: now.discussion));
      refreshForumOfThread(ref, forum: forum, viewer: viewer);
      // It had one already, which its host is not shown.
      _sayNoThread(now);
      return null;
    } catch (error) {
      if (!changes.isFor(viewer)) return null;
      final wrongForum = threadForumError(error);
      if (wrongForum != null) return (text: wrongForum, isForum: true);
      final text = threadErrorText(error);
      final isUnsure = error is EventFailure && error.isUnconfirmed;
      if (text != null && !isUnsure) return (text: text, isForum: false);

      // The page is out of date, or it may have started: the event knows.
      final now = await _readAgain();
      if (now.isGone || !changes.isFor(viewer)) return null;
      final event = now.event;
      if (text == null) {
        // For the list, where it may still be on.
        if (event != null) changes.add(EventReplaced(event));
        _say(threadRefusal(error));
        return null;
      }
      if (event != null) {
        if (_sayNoThread(event)) return null;
        final state = event.discussion?.state;
        if (state != null && state != DiscussionState.available) {
          refreshForumOfThread(ref, forum: forum, viewer: viewer);
          return null;
        }
      }
      return (text: text, isForum: false);
    } finally {
      link.close();
    }
  }

  /// The event as its page shows it from now on; null if it could not be read.
  Future<({EventDetail? event, bool isGone})> _readAgain() async {
    try {
      final event = await ref.read(freshEventProvider)(slug, viewer);
      return (event: event, isGone: false);
    } catch (e) {
      final isGone = e is EventFailure && e.kind == FailureKind.gone;
      return (event: null, isGone: isGone);
    }
  }

  /// Says why [event] has no thread to show and none to start, if so.
  bool _sayNoThread(EventDetail event) {
    final reason = event.discussion == null ? noThreadReason(event) : null;
    if (reason != null) _say(reason);
    return reason != null;
  }

  void _saySaved(EventDateRow row, EventDetail? event) {
    if (!ref.mounted) return;
    final day = event == null ? 'this date' : _day(row, event);
    _say('Your changes to $day are saved.');
  }

  String _day(EventDateRow row, EventDetail event) => dayText(
    row,
    event,
    DayStyle.short,
    viewerZone: ref.read(viewerZoneProvider).value,
    now: ref.read(eventsClockProvider)(),
  );

  void _say(String text) {
    if (ref.mounted) state = HostSaid(text);
  }
}
