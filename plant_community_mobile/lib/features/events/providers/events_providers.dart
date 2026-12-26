/// The events on screen: the list, one event, who is attending, and the
/// viewer's replies. They stay in step through [EventChanges].
///
/// Every `viewer` is `forumViewerProvider`'s value. A provider asked for
/// another viewer stays loading: its answer would be the wrong member's.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart' show Provider;
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../forum/models/cursor_page.dart';
import '../../forum/providers/forum_providers.dart'
    show PagedList, authorBlockChangesProvider, forumViewerProvider;
import '../../forum/services/forum_unlock_store.dart' show awaitForumUnlocks;
import '../models/event.dart';
import '../models/thread_event.dart';
import '../services/events_api.dart';
import '../utils/event_errors.dart';
import '../utils/event_rows.dart';

part 'events_providers.g.dart';

/// A refusal will not change on retry, so it fails at once. The events copy of
/// `forumRetry`, for [EventFailure].
Duration? eventsRetry(int retryCount, Object error) {
  if (error is EventFailure &&
      error.kind != FailureKind.offline &&
      error.kind != FailureKind.server) {
    return null;
  }
  return ProviderContainer.defaultRetry(retryCount, error);
}

/// The list's filters and the form's choices, for [viewer].
@Riverpod(retry: eventsRetry)
Future<EventOptions> eventOptions(Ref ref, String? viewer) =>
    ref.watch(forumViewerProvider) == viewer
    ? ref.watch(eventsApiProvider).options()
    : Completer<EventOptions>().future;

// ---------------------------------------------------------------------------
// Changes

/// Something that became of an event, for everything that shows it.
@immutable
sealed class EventChange {
  const EventChange(this.slug);

  final String slug;
}

/// What is now known of one date. What is null is not known, and [myReply] only
/// counts when [replyKnown]: null is then no reply.
class DateChanged extends EventChange {
  const DateChanged({
    required String slug,
    required this.date,
    this.attendingCount,
    this.myReply,
    this.replyKnown = false,
    this.cancelled,
  }) : super(slug);

  final String date;
  final int? attendingCount;
  final Reply? myReply;
  final bool replyKnown;
  final bool? cancelled;

  EventDateRow _on(EventDateRow row) => row.copyWith(
    attendingCount: attendingCount,
    myReply: replyKnown ? myReply : null,
    clearMyReply: replyKnown && myReply == null,
    cancelled: cancelled,
  );
}

/// One date was taken off; its event is still there.
class DateRemoved extends EventChange {
  const DateRemoved({required String slug, required this.date}) : super(slug);

  final String date;
}

/// The host changed the times or the note of one date. Nothing else is said of
/// it, so that a reply made meanwhile stays.
class DateSaved extends EventChange {
  const DateSaved({required String slug, required this.row}) : super(slug);

  final EventDateRow row;

  EventDateRow _on(EventDateRow old) => old.copyWith(
    startsAt: row.startsAt,
    endsAt: row.endsAt,
    localStart: row.localStart,
    localEnd: row.localEnd,
    note: row.note,
  );
}

/// The event was edited, cancelled or put back on. Apply [eventWithChanges] to
/// an answer first, like any other read: a reply or a photo can have come
/// meanwhile.
class EventReplaced extends EventChange {
  EventReplaced(this.event) : super(event.slug);

  final EventDetail event;
}

/// The event's photo was saved or taken off. Nothing else is said of the event,
/// so an edit and a photo that cross keep each other.
class PhotoSaved extends EventChange {
  const PhotoSaved({required String slug, required this.url}) : super(slug);

  /// Null for no photo.
  final String? url;
}

/// The host started the event's thread. Nothing else is said of the event.
class ThreadStarted extends EventChange {
  const ThreadStarted({required String slug, required this.discussion})
    : super(slug);

  /// Null for one that its host cannot see.
  final EventDiscussion? discussion;
}

/// The event is gone, or gone for this viewer.
class EventRemoved extends EventChange {
  const EventRemoved(super.slug);
}

/// Whether [newer] says all that [older] did, so that no reader needs both.
bool _covers(EventChange newer, EventChange older) {
  if (newer.slug != older.slug) return false;
  return switch ((newer, older)) {
    (EventRemoved(), _) ||
    (EventReplaced(), EventReplaced()) ||
    (PhotoSaved(), PhotoSaved()) ||
    (ThreadStarted(), ThreadStarted()) => true,
    (DateRemoved(:final date), DateRemoved(date: final other)) ||
    (DateRemoved(:final date), DateChanged(date: final other)) => date == other,
    (DateRemoved(:final date), DateSaved(:final row)) => date == row.uuid,
    (DateSaved(row: final a), DateSaved(row: final b)) => a.uuid == b.uuid,
    (final DateChanged a, final DateChanged b) =>
      a.date == b.date &&
          (a.attendingCount != null || b.attendingCount == null) &&
          (a.replyKnown || !b.replyKnown) &&
          (a.cancelled != null || b.cancelled == null),
    _ => false,
  };
}

/// The changes the viewer has made or met, in order. Its state is the time of
/// the last one.
///
/// A provider that shows events listens to it, and is told of each change as it
/// is made, also while no visible screen watches it. An entry is dropped only
/// once a newer one [_covers] it, which breaks no reader, however old its mark:
/// what is left is a few entries at most for each date the viewer has touched.
@Riverpod(keepAlive: true)
class EventChanges extends _$EventChanges {
  final List<({int at, EventChange change})> _log = [];

  /// Never set back, so that a mark from an earlier viewer stays recognisable.
  int _clock = 0;
  int _clearedAt = 0;

  @override
  int build() {
    ref.watch(forumViewerProvider);
    _log.clear();
    return _clearedAt = ++_clock;
  }

  /// Call before a read, and apply what came [since] to its answer.
  int mark() => state;

  void add(EventChange change) {
    // Reading the state first clears the log if the viewer has changed.
    final at = state + 1;
    _log
      ..removeWhere((entry) => _covers(change, entry.change))
      ..add((at: at, change: change));
    state = _clock = at;
  }

  /// Nothing for a mark taken for an earlier viewer.
  Iterable<EventChange> since(int mark) {
    if (state == mark || mark < _clearedAt) return const [];
    return [
      for (final (:at, :change) in _log)
        if (at > mark) change,
    ];
  }

  /// Whether [viewer] is still the one signed in. Ask before [add]ing what came
  /// of a request made for them.
  bool isFor(String? viewer) =>
      ref.mounted && ref.read(forumViewerProvider) == viewer;
}

/// [event] with [changes] made to it; null once it is removed.
EventDetail? eventWithChanges(
  EventDetail event,
  Iterable<EventChange> changes,
) {
  var now = event;
  for (final change in changes) {
    if (change.slug != event.slug) continue;
    switch (change) {
      case DateChanged():
        now = patchDate(now, change.date, change._on);
      case DateSaved(:final row):
        now = patchDate(now, row.uuid, change._on);
      case DateRemoved():
        now = withoutDate(now, change.date);
      case EventReplaced():
        now = withKeptDates(change.event, now, null);
      case PhotoSaved(:final url):
        now = now.copyWith(coverUrl: url, clearCoverUrl: url == null);
      case ThreadStarted(:final discussion):
        now = now.copyWith(
          discussion: discussion,
          clearDiscussion: discussion == null,
        );
      case EventRemoved():
        return null;
    }
  }
  return now;
}

/// [event] with [changes] made to it. What they do not tell stays as it was: see
/// [outdatesThread].
ThreadEvent? threadEventWithChanges(
  ThreadEvent? event,
  Iterable<EventChange> changes,
) {
  if (event is! LiveThreadEvent) return event;
  var LiveThreadEvent(:summary, :ended, :nextDate, :lastDate) = event;
  final (first, next, last) = (summary, nextDate, lastDate);
  for (final change in changes) {
    if (change.slug != summary.slug) continue;
    switch (change) {
      case DateChanged(:final date):
        if (nextDate?.uuid == date) nextDate = change._on(nextDate!);
      case DateSaved(:final row):
        if (nextDate?.uuid == row.uuid) nextDate = change._on(nextDate!);
        if (lastDate?.uuid == row.uuid) lastDate = change._on(lastDate!);
      case EventReplaced(:final event):
        summary = event;
        ended = event.upcomingDates.isEmpty;
        nextDate = event.nextDate;
        lastDate = event.pastDates.where((row) => !row.cancelled).firstOrNull;
      case PhotoSaved(:final url):
        summary = summary.copyWith(coverUrl: url, clearCoverUrl: url == null);
      case DateRemoved() || ThreadStarted() || EventRemoved():
        break;
    }
  }
  return identical(summary, first) &&
          identical(nextDate, next) &&
          identical(lastDate, last)
      ? event
      : LiveThreadEvent(
          summary: summary,
          ended: ended,
          nextDate: nextDate,
          lastDate: lastDate,
        );
}

/// Whether the topic has to be read again for its [event] after [change]: which
/// date is next now, or whether the event was removed or is only hidden from
/// this viewer.
bool outdatesThread(ThreadEvent? event, EventChange change) {
  if (event is! LiveThreadEvent || change.slug != event.summary.slug) {
    return false;
  }
  final next = event.nextDate?.uuid;
  return switch (change) {
    DateChanged(:final date, :final cancelled) =>
      date == next && (cancelled ?? false),
    DateRemoved(:final date) => date == next,
    DateSaved() || EventRemoved() => true,
    EventReplaced() || PhotoSaved() || ThreadStarted() => false,
  };
}

/// The event as [answer], what a write gave back, and the [changes] made since
/// [mark], from before that was sent, have it. Null once it is removed.
///
/// If another write of the whole event was answered meanwhile, nothing tells
/// which of the two the server did last, so it is read again with [read]. If
/// that fails, [answer] stands: it is what the viewer is told of.
Future<EventDetail?> eventAfterWrite(
  EventDetail answer,
  EventChanges changes,
  int mark,
  Future<EventDetail?> Function() read,
) async {
  bool isWhole(EventChange change) =>
      change is EventReplaced && change.slug == answer.slug;
  var event = answer;
  var since = mark;
  while (changes.since(since).any(isWhole)) {
    final now = changes.mark();
    EventDetail? fresh;
    try {
      fresh = await read();
    } catch (_) {}
    if (fresh == null) break;
    event = fresh;
    since = now;
  }
  return eventWithChanges(
    event,
    changes.since(since).where((change) => !isWhole(change)),
  );
}

/// What a provider that shows events does with [EventChanges]: its `build` is
/// [_start].
mixin _HearsChanges<T> on AnyNotifier<AsyncValue<T>, T> {
  String? get viewer;

  /// The first read.
  Future<T> _open(int epoch);

  /// Makes [changes] to what is on screen.
  void _take(T current, Iterable<EventChange> changes);

  /// Bumped by every read that replaces the state: an answer to an older one is
  /// dropped.
  int _epoch = 0;

  /// The newest of those reads, also once it has ended. Null while another
  /// viewer is signed in.
  Future<T>? _reading;

  EventChanges get _changes => ref.read(eventChangesProvider.notifier);

  bool _isLatest(int epoch) => ref.mounted && epoch == _epoch;

  /// The read that overtook the one of [epoch], if any: how that ends is how
  /// both end.
  Future<T>? _overtaking(int epoch) => epoch == _epoch ? null : _reading;

  Future<T> _start() {
    _epoch++;
    // Watched, so that a list left behind by its viewer, whose changes are
    // cleared, reads again if they return.
    final isTheirs = ref.watch(forumViewerProvider) == viewer;
    ref.listen(eventChangesProvider, (previous, _) {
      final current = state;
      // A read in flight takes in what came since its own mark.
      if (previous == null || current is! AsyncData<T>) return;
      final changes = _changes.since(previous);
      if (changes.isNotEmpty) _take(current.value, changes);
    });
    _reading = isTheirs ? _open(_epoch) : null;
    return _reading ?? Completer<T>().future;
  }

  /// Reads from the start, when there is nothing on screen to keep. The state
  /// tells how it went.
  Future<void> _reopen() async {
    ref.invalidateSelf();
    // Reading the state is what starts it.
    state;
    try {
      await _reading;
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------
// Lists

/// A list that is read page by page, and again when a change has made it out of
/// date. The rows stay on screen meanwhile.
mixin _Paged<T> on _HearsChanges<PagedList<T>> {
  /// The page at [next], or the first.
  Future<CursorPage<T>> _page(String? next);

  String _idOf(T row);

  /// Whether the list has to be read again after [change].
  bool _outdates(EventChange change);

  /// Whether [change] may have brought a row that [rows] lack. That can wait
  /// until the list is returned to.
  bool _lacks(List<T> rows, EventChange change) => false;

  List<T> _withChanges(List<T> rows, Iterable<EventChange> changes) => rows;

  bool _isRereading = false;

  /// Whether a refresh was asked for during another.
  bool _again = false;

  /// Whether the last reread failed or a row is missing, so that the rows may be
  /// out of date.
  bool _isStale = false;

  @override
  Future<PagedList<T>> _open(int epoch) {
    _isRereading = _again = _isStale = false;
    return _read(epoch);
  }

  /// Reads the list again with as many rows as it has, all at once. If that
  /// fails the rows stay and it throws; with no rows yet, the state tells.
  Future<void> refresh() {
    if (state is! AsyncData<PagedList<T>>) return _reopen();
    if (!_isRereading) return _reread();
    _again = true;
    return _reading!;
  }

  /// The viewer has blocked or unblocked a member: the server may leave out
  /// other rows now. A read on its way is made again; else the rows wait for
  /// [catchUp].
  void _onBlock() => _again = _isStale = true;

  /// For a screen to call when it is returned to: [refresh], but only if the
  /// rows may be out of date.
  Future<void> catchUp() async {
    if (_isStale && state is AsyncData<PagedList<T>>) await _makeUp();
  }

  /// Adds the next page. If that fails the rows stay and it throws, and it can
  /// be asked for again.
  Future<void> loadMore() async {
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;
    _setLoadingMore(true);
    // A reread goes on to the next page: this cursor may be out of date by then.
    if (_isRereading || _isStale) return _makeUp();

    final epoch = _epoch;
    final changes = _changes;
    final mark = changes.mark();
    CursorPage<T>? page;
    Object? failure;
    try {
      page = await _page(current.nextUrl);
    } catch (e) {
      failure = e;
    }
    // A reread that began meanwhile brings this page too, or fails for both.
    if (!_isLatest(epoch)) {
      await _overtaking(epoch);
      return;
    }
    if (page == null) {
      // The server no longer takes this cursor, and never will.
      if (failure is EventFailure && failure.status == 404) return _reread();
      _setLoadingMore(false);
      throw failure!;
    }
    final rows = state.requireValue.items;
    final added = _withChanges(
      _unlisted(page.items, rows),
      changes.since(mark),
    );
    state = AsyncData(
      PagedList(items: [...rows, ...added], nextUrl: page.next),
    );
  }

  @override
  void _take(PagedList<T> current, Iterable<EventChange> changes) {
    state = AsyncData(
      PagedList(
        items: _withChanges(current.items, changes),
        nextUrl: current.nextUrl,
        isLoadingMore: current.isLoadingMore,
      ),
    );
    // One that is running checks for itself.
    if (_isRereading) return;
    if (changes.any((change) => _lacks(current.items, change))) _isStale = true;
    if (changes.any(_outdates)) _reread().ignore();
  }

  /// The reread under way, or else a new one.
  Future<void> _makeUp() => _isRereading ? _reading! : _reread();

  Future<void> _reread() {
    _isRereading = true;
    return _reading = _replace(++_epoch);
  }

  Future<PagedList<T>> _replace(int epoch) async {
    try {
      final list = await _read(epoch, atLeast: state.requireValue.items.length);
      if (_isLatest(epoch)) {
        // Before the state changes: a change from then on needs a new one.
        _isRereading = false;
        state = AsyncData(list);
      }
      return list;
    } catch (_) {
      if (_isLatest(epoch)) {
        _isRereading = false;
        _isStale = true;
        _setLoadingMore(false);
      }
      rethrow;
    }
  }

  /// The list with [atLeast] so many rows, and one page more if that is being
  /// waited for.
  Future<PagedList<T>> _read(int epoch, {int atLeast = 0}) async {
    final changes = _changes;
    while (true) {
      _again = false;
      final mark = changes.mark();
      var page = await _page(null);
      final rows = _unlisted(page.items, const []);
      var hasExtra = false;
      while (_isLatest(epoch) && page.next != null) {
        if (rows.length >= atLeast) {
          if (hasExtra || !(state.asData?.value.isLoadingMore ?? false)) break;
          hasExtra = true;
        }
        page = await _page(page.next);
        rows.addAll(_unlisted(page.items, rows));
      }
      // Nobody waits for it any more.
      if (!_isLatest(epoch)) return PagedList(items: rows);
      final since = changes.since(mark);
      if (_again || since.any(_outdates)) continue;
      _isStale = since.any((change) => _lacks(rows, change));
      return PagedList(items: _withChanges(rows, since), nextUrl: page.next);
    }
  }

  /// The rows of [page] that are not in [rows]: pages can overlap.
  List<T> _unlisted(List<T> page, List<T> rows) {
    final have = {for (final row in rows) _idOf(row)};
    return [
      for (final row in page)
        if (have.add(_idOf(row))) row,
    ];
  }

  void _setLoadingMore(bool isLoadingMore) {
    final current = state.requireValue;
    state = AsyncData(
      PagedList(
        items: current.items,
        nextUrl: current.nextUrl,
        isLoadingMore: isLoadingMore,
      ),
    );
  }
}

/// What the list is filtered by. Kept while the app runs, so that it is there
/// again after leaving the tab. Signing in keeps them, but for the personal one;
/// signing out, or another account, starts with none.
@Riverpod(keepAlive: true)
class EventsFilter extends _$EventsFilter {
  String? _viewer;

  @override
  EventFilters build() {
    final before = _viewer;
    final viewer = _viewer = ref.watch(forumViewerProvider);
    final filters = stateOrNull;
    if (filters == null || before != null || viewer == null) {
      return const EventFilters();
    }
    return EventFilters(
      when: filters.when,
      category: filters.category,
      city: filters.city,
    );
  }

  void set(EventFilters filters) => state = filters;
}

/// Whether [row] is cancelled now. An event lists only some of its dates, but
/// cancelling it takes all that have not ended.
bool _isOff(DateCard row, EventDetail event) =>
    findDate(event, row.uuid)?.cancelled ??
    (row.cancelled ||
        event.status == EventStatus.cancelled &&
            row.endsAt.isAfter(DateTime.now()));

List<DateCard> _rowsWithChanges(
  List<DateCard> rows,
  Iterable<EventChange> changes,
) => changes.fold(rows, (rows, change) {
  return [
    for (final row in rows)
      ?switch (change) {
        DateChanged(:final date) when row.uuid == date =>
          change._on(row) as DateCard,
        DateSaved(row: final saved) when row.uuid == saved.uuid =>
          change._on(row) as DateCard,
        DateRemoved(:final date) when row.uuid == date => null,
        EventRemoved(:final slug) when row.event.slug == slug => null,
        EventReplaced(:final event) when row.event.slug == event.slug =>
          row.copyWith(event: event, cancelled: _isOff(row, event)),
        PhotoSaved(:final slug, :final url) when row.event.slug == slug =>
          row.copyWith(
            event: row.event.copyWith(
              coverUrl: url,
              clearCoverUrl: url == null,
            ),
          ),
        _ => row,
      },
  ];
});

/// The dates that match [filters]. A reply changes its row in place, also where
/// the row no longer matches: it goes with the next refresh. A date that a reply
/// brings under Attending comes when the list [catchUp]s, and so does what a
/// block or an unblock of a host changes.
@Riverpod(retry: eventsRetry)
class EventsList extends _$EventsList
    with _HearsChanges<PagedList<DateCard>>, _Paged<DateCard> {
  @override
  Future<PagedList<DateCard>> build(EventFilters filters, String? viewer) {
    ref.listen(authorBlockChangesProvider, (_, _) => _onBlock());
    return _start();
  }

  @override
  Future<CursorPage<DateCard>> _page(String? next) {
    final api = ref.read(eventsApiProvider);
    return next == null ? api.list(filters) : api.nextPage(next);
  }

  @override
  String _idOf(DateCard row) => row.uuid;

  /// An edit can have moved the rows.
  @override
  bool _outdates(EventChange change) =>
      change is EventReplaced || change is DateSaved;

  @override
  bool _lacks(List<DateCard> rows, EventChange change) =>
      filters.mine == MineFilter.attending &&
      change is DateChanged &&
      change.replyKnown &&
      change.myReply == Reply.attending &&
      !rows.any((row) => row.uuid == change.date);

  @override
  List<DateCard> _withChanges(
    List<DateCard> rows,
    Iterable<EventChange> changes,
  ) => _rowsWithChanges(rows, changes);
}

/// The soonest event anywhere, for the forum: the first row of the upcoming
/// list. Null when nothing is coming up. A change that can make it another one
/// has it asked for again; what is on screen stays meanwhile, and if that fails.
@Riverpod(retry: eventsRetry)
class NextEvent extends _$NextEvent with _HearsChanges<DateCard?> {
  /// Whether an answer is on its way, the first included.
  bool _isReading = false;

  /// Whether that one has to be asked for again.
  bool _again = false;

  @override
  Future<DateCard?> build(String? viewer) => _start();

  @override
  Future<DateCard?> _open(int epoch) async {
    _isReading = true;
    try {
      return await _read(epoch);
    } finally {
      if (_isLatest(epoch)) _isReading = false;
    }
  }

  /// Asks again, for what an answer already on its way may not know. It throws
  /// if that fails.
  Future<void> refresh() {
    // Of no matter if none is on its way: a new one starts without it.
    _again = true;
    return catchUp();
  }

  /// Asks again, unless an answer is on its way: that will do. It throws if that
  /// fails.
  Future<void> catchUp() async {
    final current = state;
    if (_isReading) {
      await _reading;
    } else if (current is AsyncData<DateCard?>) {
      await _reread();
    } else {
      // It failed, though it may be about to be tried again.
      ref.invalidateSelf();
      // Reading the state is what starts it.
      state;
      await _reading;
    }
  }

  /// Whether [change] can have made another date the soonest, other than by
  /// taking this one off.
  bool _mayPrecede(EventChange change) => switch (change) {
    EventReplaced() || DateSaved() => true,
    DateChanged(:final cancelled) => cancelled == false,
    DateRemoved() || EventRemoved() || PhotoSaved() || ThreadStarted() => false,
  };

  DateCard? _first(List<DateCard> rows, Iterable<EventChange> changes) =>
      _rowsWithChanges(
        rows,
        changes,
      ).where((row) => !row.cancelled).firstOrNull;

  Future<DateCard?> _reread() {
    _isReading = true;
    return _reading = _replace(++_epoch);
  }

  Future<DateCard?> _replace(int epoch) async {
    try {
      final next = await _read(epoch);
      if (_isLatest(epoch)) {
        // Before the state changes: a change from then on needs a new one.
        _isReading = false;
        state = AsyncData(next);
      }
      return next;
    } catch (_) {
      if (_isLatest(epoch)) _isReading = false;
      rethrow;
    }
  }

  Future<DateCard?> _read(int epoch) async {
    final api = ref.read(eventsApiProvider);
    final changes = _changes;
    while (true) {
      _again = false;
      final mark = changes.mark();
      final page = await api.list(const EventFilters());
      // Nobody waits for it any more.
      if (!_isLatest(epoch)) return null;
      final since = changes.since(mark);
      if (_again || since.any(_mayPrecede)) continue;
      return _first(page.items, since);
    }
  }

  @override
  void _take(DateCard? current, Iterable<EventChange> changes) {
    final now = _first([?current], changes);
    state = AsyncData(now);
    // One that is running checks for itself.
    if (_isReading) return;
    if (current != null && now == null || changes.any(_mayPrecede)) {
      _reread().ignore();
    }
  }
}

/// Who is attending one date, for a signed-in [viewer]. Read again when the
/// viewer's reply to it changes, or the viewer blocks or unblocks a member.
@Riverpod(retry: eventsRetry)
class EventAttendees extends _$EventAttendees
    with _HearsChanges<PagedList<MemberCard>>, _Paged<MemberCard> {
  @override
  Future<PagedList<MemberCard>> build(
    String slug,
    String date,
    String? viewer,
  ) {
    ref.listen(authorBlockChangesProvider, (_, _) {
      _onBlock();
      // The event's page does not catch up when it is returned to.
      if (state is AsyncData<PagedList<MemberCard>>) _makeUp().ignore();
    });
    return _start();
  }

  @override
  Future<CursorPage<MemberCard>> _page(String? next) =>
      ref.read(eventsApiProvider).attendees(slug, date, next: next);

  @override
  String _idOf(MemberCard row) => row.username;

  @override
  bool _outdates(EventChange change) =>
      change is DateChanged && change.replyKnown && change.date == date;
}

// ---------------------------------------------------------------------------
// One event

const _eventGone = EventFailure(
  FailureKind.gone,
  "This event isn't available.",
  status: 404,
);

/// Reads an event straight from the server. Says so if it is gone, whoever still
/// waits for this. A page or a form that has read the event has the forum
/// unlocks sent with this too; to read it first, see [_readEvent].
Future<EventDetail> fetchEvent(
  EventsApi api,
  EventChanges changes,
  String slug,
  String? viewer, {
  String? date,
}) async {
  try {
    return await api.detail(slug, date: date);
  } on EventFailure catch (e) {
    if (e.kind == FailureKind.gone && changes.isFor(viewer)) {
      changes.add(EventRemoved(slug));
    }
    rethrow;
  }
}

/// [fetchEvent], with the changes made meanwhile. It waits for the forum unlocks
/// first: without them the server tells nothing of a thread in a password forum.
/// [date] is asked for once the request is about to go. Only the call itself
/// needs [ref]: its page can close before the answer.
Future<EventDetail> _readEvent(
  Ref ref,
  EventChanges changes,
  String slug,
  String? viewer,
  String? Function() date,
) async {
  final api = ref.read(eventsApiProvider);
  await awaitForumUnlocks(ref, viewer);
  final mark = changes.mark();
  final fresh = await fetchEvent(api, changes, slug, viewer, date: date());
  if (!changes.isFor(viewer)) return fresh;
  return eventWithChanges(fresh, changes.since(mark)) ?? (throw _eventGone);
}

/// The event as it is now. A page of it that is open shows it too, at the date
/// chosen there.
Future<EventDetail> _freshEvent(
  Ref ref,
  EventChanges changes,
  String slug,
  String? viewer,
  String? date,
) {
  final page = eventDetailProvider(slug, viewer);
  return ref.read(page.exists)
      ? ref.read(page.notifier).reload()
      : _readEvent(ref, changes, slug, viewer, () => date);
}

/// Reads the event `slug` for `viewer`, for the form that edits it: what a page
/// has can be old.
final freshEventProvider =
    Provider<Future<EventDetail> Function(String slug, String? viewer)>(
      (ref) =>
          (slug, viewer) => _freshEvent(
            ref,
            ref.read(eventChangesProvider.notifier),
            slug,
            viewer,
            null,
          ),
    );

/// One event, `eventDetailProvider(slug, viewer)`. Which of its dates is on
/// screen is the screen's to know, so that another one shows without loading.
///
/// An event that is gone is an error of kind [FailureKind.gone], also when it
/// goes while on screen. Riverpod keeps the last value beside an error, so look
/// at the error first.
@Riverpod(retry: eventsRetry)
class EventDetailNotifier extends _$EventDetailNotifier
    with _HearsChanges<EventDetail> {
  /// The date last chosen, and the one the server last answered for, whether it
  /// knew it or not.
  String? _asked;
  String? _answered;

  /// The date that the read under way asks for. Null when there is none, or it
  /// asks for no date.
  String? _asking;
  bool _isReported = false;
  Future<void>? _loadingAll;

  @override
  Future<EventDetail> build(String slug, String? viewer) => _start();

  @override
  Future<EventDetail> _open(int epoch) {
    _asking = null;
    return _read(epoch, isFirst: true);
  }

  /// The event with the date last chosen, as it is to be shown. A read that is
  /// overtaken ends as the newer one does, which asks for that date too.
  Future<EventDetail> _read(int epoch, {bool isFirst = false}) async {
    var asked = _asked;
    final EventDetail fresh;
    try {
      fresh = await _readEvent(
        ref,
        _changes,
        slug,
        viewer,
        // A date chosen as the page opens goes with the first request.
        () => isFirst ? asked = _asked : asked,
      );
    } catch (_) {
      final newer = _overtaking(epoch);
      if (newer == null) rethrow;
      return newer;
    }
    if (!_isLatest(epoch)) return _overtaking(epoch) ?? fresh;
    _answered = asked;
    final shown = state.asData?.value;
    return _withReport(
      shown == null ? fresh : withKeptDates(fresh, shown, asked),
    );
  }

  /// Makes sure that [date] is there if the server knows it: an event lists only
  /// some of its dates. Null is the next one. What is on screen stays. It throws
  /// if the date could not be looked up; with no event yet, the state tells.
  ///
  /// Called as the page opens, before its first frame, it costs no extra request.
  /// Nor does it while a [refresh] asks for that date.
  Future<void> load(String? date) async {
    _asked = date;
    if (state is! AsyncData<EventDetail>) {
      try {
        await _reading;
      } catch (_) {
        return;
      }
      // Or another date was chosen meanwhile.
      if (!ref.mounted || _asked != date) return;
    }
    final event = state.asData?.value;
    if (event == null || date == null || date == _answered) return;
    if (findDate(event, date) != null) return;
    await _unlessGone(_asking == date ? _reading! : reload());
  }

  /// Reads the event again, with [date], the one chosen. If that fails the
  /// event stays and it throws. An event that is gone, or none yet, is for the
  /// state to tell.
  Future<void> refresh(String? date) async {
    _asked = date;
    if (state is! AsyncData<EventDetail>) return _reopen();
    await _unlessGone(reload());
  }

  Future<void> _unlessGone(Future<void> read) async {
    try {
      await read;
    } on EventFailure catch (e) {
      if (e.kind != FailureKind.gone) rethrow;
    }
  }

  /// [refresh] with the date last chosen, for a caller that does not know it.
  Future<void> refreshAsAsked() => refresh(_asked);

  /// The event as the server has it now, on screen too if there is one. Unlike
  /// [refresh] it throws whatever went wrong. It asks for the date last chosen,
  /// so that it can overtake a [load] of that.
  Future<EventDetail> reload() {
    if (state is! AsyncData<EventDetail>) {
      return _readEvent(ref, _changes, slug, viewer, () => _asked);
    }
    _asking = _asked;
    return _reading = _replace(++_epoch);
  }

  Future<EventDetail> _replace(int epoch) async {
    try {
      final event = await _read(epoch);
      if (_isLatest(epoch)) state = AsyncData(event);
      return event;
    } finally {
      if (epoch == _epoch) _asking = null;
    }
  }

  /// Adds every upcoming date. It throws if that fails, and changes nothing.
  Future<void> loadAllDates() =>
      _loadingAll ??= _loadAllDates().whenComplete(() => _loadingAll = null);

  Future<void> _loadAllDates() async {
    final epoch = _epoch;
    final changes = _changes;
    final mark = changes.mark();
    final all = await ref.read(eventsApiProvider).allUpcomingDates(slug);
    if (!ref.mounted) return;
    final event = state.asData?.value;
    if (event == null) return;
    final since = changes.since(mark);
    // The dates may be other ones by now.
    if (epoch != _epoch ||
        since.any((c) => c is EventReplaced && c.slug == slug)) {
      return _loadAllDates();
    }
    final now = eventWithChanges(addAllDates(event, all), since);
    if (now != null) state = AsyncData(now);
  }

  /// The viewer has reported the event. Only its page shows that.
  void markReported() {
    _isReported = true;
    final event = state.asData?.value;
    if (event != null) state = AsyncData(event.copyWith(hasReported: true));
  }

  @override
  void _take(EventDetail current, Iterable<EventChange> changes) {
    final event = eventWithChanges(current, changes);
    state = event == null
        ? AsyncError(_eventGone, StackTrace.current)
        : AsyncData(_withReport(event));
  }

  EventDetail _withReport(EventDetail event) =>
      _isReported ? event.copyWith(hasReported: true) : event;
}

// ---------------------------------------------------------------------------
// Replies

/// Why a reply was not taken.
@immutable
class ReplyFailure {
  const ReplyFailure({
    required this.row,
    required this.text,
    this.from,
    this.code,
    this.isClosed = false,
    this.isDateGone = false,
  });

  /// The date it was for, as it was when pressed.
  final EventDateRow row;
  final String text;

  /// Who sent the reply: an event's page and its card in a thread can both be
  /// open, and only the one it was sent from says what became of it.
  final Object? from;

  /// The server's word for the refusal.
  final String? code;

  /// The date, or its whole event, takes no replies any more. If it is on
  /// screen, the page should stay on it, though it may not be the next one now.
  final bool isClosed;

  /// The date was taken off: the message is for whichever shows.
  final bool isDateGone;
}

@immutable
class EventRepliesState {
  const EventRepliesState({this.sending = const {}, this.failure});

  /// The replies being sent, by date. Null withdraws one.
  final Map<String, Reply?> sending;
  final ReplyFailure? failure;

  /// [row] with the reply now being sent, if any.
  EventDateRow withReply(EventDateRow row) {
    if (!sending.containsKey(row.uuid)) return row;
    final reply = sending[row.uuid];
    return row.copyWith(myReply: reply, clearMyReply: reply == null);
  }

  /// What to say under [date], the one on screen, of a reply sent [from] there.
  String? failureFor(String? date, {Object? from}) {
    final failure = this.failure;
    if (failure == null || failure.from != from) return null;
    return failure.isDateGone || failure.row.uuid == date ? failure.text : null;
  }
}

/// [viewer]'s replies to an event's dates, for its page and for its card in a
/// thread. A reply shows at once, for its own date only, and goes back with a
/// message if it is refused. Ported from web/src/hooks/useEventReplies.ts.
@riverpod
class EventReplies extends _$EventReplies {
  final Set<String> _busy = {};

  @override
  EventRepliesState build(String slug, String? viewer) =>
      const EventRepliesState();

  /// Pressing the reply already given withdraws it. A date with one on its way
  /// takes no other. Never throws. See [ReplyFailure.from].
  Future<void> send(EventDateRow row, Reply pressed, {Object? from}) async {
    final uuid = row.uuid;
    if (!_busy.add(uuid)) return;
    // The answer is for the list too, after this screen has closed.
    final link = ref.keepAlive();
    final changes = ref.read(eventChangesProvider.notifier);
    final reply = row.myReply == pressed ? null : pressed;
    state = EventRepliesState(sending: {...state.sending, uuid: reply});
    try {
      final answer = await ref.read(eventsApiProvider).reply(slug, uuid, reply);
      if (changes.isFor(viewer)) {
        changes.add(
          DateChanged(
            slug: slug,
            date: uuid,
            attendingCount: answer.attendingCount,
            myReply: answer.myReply,
            replyKnown: true,
          ),
        );
      }
      _settle(uuid);
    } catch (error) {
      // Before any reread, which must not show it as given.
      _settle(uuid);
      if (changes.isFor(viewer)) await _refuse(row, error, changes, from);
    } finally {
      _busy.remove(uuid);
      link.close();
    }
  }

  /// For a move to another date. A message about one date waits there.
  void leaveDate() {
    if (state.failure?.isDateGone ?? false) _fail(null);
  }

  void _settle(String uuid) {
    if (!ref.mounted) return;
    state = EventRepliesState(
      sending: {...state.sending}..remove(uuid),
      failure: state.failure,
    );
  }

  void _fail(ReplyFailure? failure) =>
      state = EventRepliesState(sending: state.sending, failure: failure);

  Future<void> _refuse(
    EventDateRow row,
    Object error,
    EventChanges changes,
    Object? from,
  ) async {
    final uuid = row.uuid;
    if (error is EventFailure && error.kind == FailureKind.gone) {
      _fail(
        ReplyFailure(
          row: row,
          text: 'The date you replied to was taken off.',
          from: from,
          isDateGone: true,
        ),
      );
      // Said before the reread, which tells whether the event is gone too.
      changes.add(DateRemoved(slug: slug, date: uuid));
      try {
        await _reread(uuid, changes);
      } on EventFailure {
        // With no answer, the refusal is all there is to go by.
      }
      return;
    }

    final code = error is EventFailure ? error.code : null;
    // `not_live`: the whole event was cancelled.
    final isClosed = const {
      'date_cancelled',
      'date_over',
      'not_live',
    }.contains(code);
    final reason = eventErrorText(error);
    _fail(
      ReplyFailure(
        row: row,
        text: isClosed ? reason : 'Your reply was not saved. $reason',
        from: from,
        code: code,
        isClosed: isClosed,
      ),
    );
    if (!isClosed) return;
    if (code == 'date_cancelled') {
      changes.add(DateChanged(slug: slug, date: uuid, cancelled: true));
    }
    try {
      final now = await _reread(uuid, changes);
      if (code == 'not_live' && changes.isFor(viewer)) {
        changes.add(EventReplaced(now));
      }
    } on EventFailure {
      // The message stands, and the page can be refreshed.
    }
  }

  /// The event as it is now: on its page if one is open, for the date chosen
  /// there, or else with [date].
  Future<EventDetail> _reread(String date, EventChanges changes) =>
      _freshEvent(ref, changes, slug, viewer, date);
}
