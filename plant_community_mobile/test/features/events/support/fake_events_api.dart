import 'dart:async';

import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';

/// One request made of [FakeEventsApi].
typedef EventsCall = ({String method, List<Object?> args});

/// The events API in memory, shared by every events test. Set the answers,
/// make a method fail or hold it open, then read what was asked.
class FakeEventsApi implements EventsApi {
  EventOptions optionsResult = const EventOptions();
  CursorPage<DateCard> listResult = const CursorPage(items: []);

  /// Later pages of [list], by the address asked for.
  Map<String, CursorPage<DateCard>> pages = {};

  /// Unset, [detail] finds no event.
  EventDetail? detailResult;
  List<EventDateRow> allDatesResult = const [];
  ReplyResult replyResult = (attendingCount: 1, myReply: Reply.attending);
  CursorPage<MemberCard> attendeesResult = const CursorPage(items: []);

  /// The new event. Unset, [create] publishes [detailResult].
  CreatedEvent? createResult;

  /// The event as [update] leaves it. Unset, that is [detailResult].
  EventDetail? updateResult;

  /// The event as [setCover] and [removeCover] leave it. Unset, they find none.
  EventDetail? coverResult;

  /// The event as cancelling it or a date, or putting either back on, leaves it.
  /// Unset, that is [detailResult].
  EventDetail? actionResult;

  /// The event as [startThread] leaves it. Unset, that is [detailResult].
  EventDetail? threadResult;

  /// The date as [updateDate] leaves it. Unset, it finds none.
  EventDateRow? dateResult;

  /// Later pages of [attendees], by the address asked for.
  Map<String, CursorPage<MemberCard>> attendeePages = {};

  /// What a method throws, by its name, until removed.
  final Map<String, Object> failures = {};

  /// Every request, in order.
  final List<EventsCall> calls = [];

  final Map<String, Completer<void>> _holds = {};

  /// Keeps [method] unanswered until the returned completer completes.
  Completer<void> hold(String method) => _holds[method] = Completer<void>();

  List<EventsCall> callsTo(String method) =>
      calls.where((c) => c.method == method).toList();

  /// The answer and the failure are read after a hold ends.
  Future<T> _answer<T>(
    String method,
    List<Object?> args,
    T Function() result,
  ) async {
    calls.add((method: method, args: args));
    await _holds[method]?.future;
    final failure = failures[method];
    if (failure != null) throw failure;
    return result();
  }

  @override
  Future<EventOptions> options() => _answer('options', [], () => optionsResult);

  @override
  Future<CursorPage<DateCard>> list(EventFilters filters) =>
      _answer('list', [filters], () => listResult);

  @override
  Future<CursorPage<DateCard>> nextPage(String next) => _answer('nextPage', [
    next,
  ], () => pages[next] ?? const CursorPage(items: []));

  static EventDetail _found(EventDetail? event) =>
      event ??
      (throw const EventFailure(
        FailureKind.gone,
        "This event isn't available.",
        status: 404,
      ));

  @override
  Future<EventDetail> detail(String slug, {String? date}) =>
      _answer('detail', [slug, date], () => _found(detailResult));

  @override
  Future<List<EventDateRow>> allUpcomingDates(String slug) =>
      _answer('allUpcomingDates', [slug], () => allDatesResult);

  @override
  Future<ReplyResult> reply(String slug, String date, Reply? reply) =>
      _answer('reply', [slug, date, reply], () => replyResult);

  @override
  Future<CursorPage<MemberCard>> attendees(
    String slug,
    String date, {
    String? next,
  }) => _answer(
    'attendees',
    [slug, date, next],
    () => next == null
        ? attendeesResult
        : attendeePages[next] ?? const CursorPage(items: []),
  );

  @override
  Future<void> report(String slug, ReportReason reason, String detail) =>
      _answer('report', [slug, reason, detail], () {});

  /// Its args are the body and the key.
  @override
  Future<CreatedEvent> create(
    Map<String, Object?> body, {
    required String key,
  }) => _answer('create', [
    body,
    key,
  ], () => createResult ?? CreatedEvent(_found(detailResult)));

  @override
  Future<EventDetail> update(String slug, Map<String, Object?> body) => _answer(
    'update',
    [slug, body],
    () => _found(updateResult ?? detailResult),
  );

  @override
  Future<EventDetail> setCover(String slug, String path) =>
      _answer('setCover', [slug, path], () => _found(coverResult));

  @override
  Future<EventDetail> removeCover(String slug) =>
      _answer('removeCover', [slug], () => _found(coverResult));

  Future<EventDetail> _act(String method, List<Object?> args) =>
      _answer(method, args, () => _found(actionResult ?? detailResult));

  @override
  Future<EventDetail> cancel(String slug) => _act('cancel', [slug]);

  @override
  Future<EventDetail> restore(String slug) => _act('restore', [slug]);

  @override
  Future<EventDetail> cancelDate(String slug, String date) =>
      _act('cancelDate', [slug, date]);

  @override
  Future<EventDetail> restoreDate(String slug, String date) =>
      _act('restoreDate', [slug, date]);

  @override
  Future<EventDetail> startThread(String slug, String forum) => _answer(
    'startThread',
    [slug, forum],
    () => _found(threadResult ?? detailResult),
  );

  @override
  Future<EventDateRow> updateDate(
    String slug,
    String date,
    Map<String, Object?> body,
  ) => _answer(
    'updateDate',
    [slug, date, body],
    () =>
        dateResult ??
        (throw const EventFailure(FailureKind.gone, 'Gone.', status: 404)),
  );
}
