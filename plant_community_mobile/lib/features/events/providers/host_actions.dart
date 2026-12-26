/// What the host does to an event from its page: cancels it or one of its
/// dates, puts either back on, and changes one date. Ported from
/// web/src/hooks/useHostActions.ts and HostBar.tsx.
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
    final mark = changes.mark();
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
        now = await _read(row?.uuid ?? shown?.uuid, changes);
      }
      if (!changes.isFor(viewer)) return null;
      if (error != null && isForbidden(error)) {
        final latest = now == null
            ? null
            : eventWithChanges(now, changes.since(mark));
        if (latest != null) changes.add(EventReplaced(latest));
        _say(hostActionRefusal(error, act, ''));
        return null;
      }

      final (:event, :unchecked) = now == null
          ? (event: null, unchecked: null)
          : await _withDates(
              now,
              action,
              shown,
              changes,
              hasFailed: error != null,
            );
      if (!changes.isFor(viewer)) return null;
      final latest = event == null
          ? null
          : eventWithChanges(event, changes.since(mark));
      if (event == null || latest == null) {
        final state = act == HostAct.cancel ? 'cancelled' : 'back on';
        return 'We couldn’t confirm that it’s $state. Check your connection, '
            'then try again.';
      }
      for (final uuid in {?row?.uuid, ?shown?.uuid}) {
        if (findDate(event, uuid) == null) {
          changes.add(DateRemoved(slug: slug, date: uuid));
        }
      }
      changes.add(EventReplaced(latest));

      final isOff = row == null
          ? event.status == EventStatus.cancelled
          : findDate(event, row.uuid)?.cancelled;
      // Whoever did it.
      if (isOff == (act == HostAct.cancel)) {
        _say(
          outcomeText(
            event,
            act,
            row,
            unchecked: unchecked,
            dayOf: (row) => _day(row, event),
          ),
        );
        return null;
      }
      final what = row == null ? 'This event' : _day(row, event);
      if (isOff == null) {
        _say('$what was taken off.');
        return null;
      }
      if (error is EventFailure && error.isUnconfirmed) {
        final still = act == HostAct.cancel ? 'still on' : 'still cancelled';
        return 'That didn’t go through, so it’s $still. Try again.';
      }
      _say(hostActionRefusal(error ?? '', act, what));
      return null;
    } on EventFailure {
      // The event is gone, as its page says.
      return null;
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
      return await ref.read(eventsApiProvider).detail(slug, date: date);
    } on EventFailure catch (e) {
      if (e.kind != FailureKind.gone) return null;
      if (changes.isFor(viewer)) changes.add(EventRemoved(slug));
      rethrow;
    }
  }

  /// The event as it is now, on its page too. Null if that cannot be told; it
  /// throws if the event is gone.
  Future<EventDetail?> _reload() async {
    try {
      return await ref.read(freshEventProvider)(slug, viewer);
    } on EventFailure catch (e) {
      if (e.kind == FailureKind.gone) rethrow;
      return null;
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
    final link = ref.keepAlive();
    final changes = ref.read(eventChangesProvider.notifier);
    try {
      final saved = await ref
          .read(eventsApiProvider)
          .updateDate(slug, uuid, body);
      _unanswered.remove(uuid);
      if (!changes.isFor(viewer)) return;
      changes.add(DateSaved(slug: slug, row: saved));
      final event = _event;
      final day = event == null ? 'this date' : _day(saved, event);
      _say('Your changes to $day are saved.');
    } on EventFailure catch (e) {
      if (!changes.isFor(viewer)) return;
      if (e.isUnconfirmed) {
        _unanswered[uuid] = {...unansweredOf(uuid), ...body};
      }
      // The date is not as the page shows it.
      if (e.status == 409) _reload().ignore();
      if (e.kind != FailureKind.gone) rethrow;
      _unanswered.remove(uuid);
      try {
        await _reload();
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
  /// page is read again to show which it was. Without that answer either, it
  /// goes again next time.
  Future<void> leaveDate(String date) async {
    final left = _unanswered[date];
    if (left == null || !ref.mounted) return;
    try {
      if (await _reload() == null) return;
    } on EventFailure {
      return;
    }
    if (identical(_unanswered[date], left)) _unanswered.remove(date);
  }

  EventDetail? get _event => ref.read(eventDetailProvider(slug, viewer)).value;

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
