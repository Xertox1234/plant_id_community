import 'package:dio/dio.dart' show Options, Response;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../services/api_service.dart';
import '../../forum/models/cursor_page.dart';
import '../models/event.dart';

enum FailureKind { offline, rateLimited, server, refused, gone }

/// What every failed events request throws.
class EventFailure implements Exception {
  const EventFailure(
    this.kind,
    this.message, {
    this.status,
    this.code,
    this.fields = const {},
  });

  /// A 404 is `gone` only on a route [underEvent]; elsewhere it is a refusal.
  factory EventFailure.fromApi(ApiException e, {required bool underEvent}) {
    final status = e.statusCode;
    final (kind, message) = switch (status) {
      null => (FailureKind.offline, 'Check your connection and try again.'),
      404 when underEvent => (FailureKind.gone, "This event isn't available."),
      429 => (FailureKind.rateLimited, 'Too many requests. Try again later.'),
      >= 500 => (FailureKind.server, _wentWrong),
      // A proxy's HTML page is not a message for the member.
      _ => (FailureKind.refused, e.unstructured ? _wentWrong : e.message),
    };
    return EventFailure(
      kind,
      message,
      // A proxy's 403 is not our refusal: nothing may read it as one.
      status: status == 403 && e.unstructured ? null : status,
      code: e.code,
      fields: _firstMessages(e.body?['errors']),
    );
  }

  final FailureKind kind;
  final String message;

  /// The HTTP status, when the server answered. Left out of a 403 that is not
  /// ours.
  final int? status;
  final String? code;

  /// The first message for each input, by name ("repeat.until").
  final Map<String, String> fields;

  /// Whether a write may have happened although it failed.
  bool get isUnconfirmed =>
      kind == FailureKind.offline || kind == FailureKind.server;

  @override
  String toString() => 'EventFailure(${kind.name}, $status): $message';
}

const _wentWrong = 'Something went wrong. Try again.';

/// The first message of each input. A nested input's name is dotted.
Map<String, String> _firstMessages(Object? errors, [String prefix = '']) {
  final found = <String, String>{};
  if (errors is! Map) return found;
  for (final MapEntry(:key, :value) in errors.entries) {
    // A bare string under `detail` is the whole request's message.
    if (prefix.isEmpty && key == 'detail' && value is String) continue;
    final name = '$prefix$key';
    final first = value is List ? value.firstOrNull : value;
    if (first is String) {
      found[name] = first;
    } else {
      found.addAll(_firstMessages(first, '$name.'));
    }
  }
  return found;
}

/// Why a new event has no forum thread, though one was asked for.
class ThreadError {
  const ThreadError({required this.code, required this.message});

  final String code;
  final String message;
}

/// A published event. With a [threadError] it is live all the same.
class CreatedEvent {
  const CreatedEvent(this.event, {this.threadError});

  factory CreatedEvent.fromJson(Map<String, dynamic> json) {
    final error = json['thread_error'];
    return CreatedEvent(
      EventDetail.fromJson(json),
      threadError: error is Map
          ? ThreadError(
              code: '${error['code'] ?? ''}',
              message: '${error['message'] ?? ''}',
            )
          : null,
    );
  }

  final EventDetail event;
  final ThreadError? threadError;
}

/// The events API (`/api/v1/events/`). Failures are [EventFailure]s. An
/// interface so tests can inject a fake, like `ForumApi`.
abstract interface class EventsApi {
  Future<EventOptions> options();

  Future<CursorPage<DateCard>> list(EventFilters filters);

  /// A later page of [list], by its `next`, which already carries the filters.
  Future<CursorPage<DateCard>> nextPage(String next);

  /// [date] is a uuid to list even if it lies past the page's limits.
  Future<EventDetail> detail(String slug, {String? date});

  /// Every upcoming date of one event, cancelled ones too.
  Future<List<EventDateRow>> allUpcomingDates(String slug);

  /// A null [reply] withdraws it.
  Future<ReplyResult> reply(String slug, String date, Reply? reply);

  /// A page of those attending one date; [next] is a later page's address.
  /// Signed-in members only.
  Future<CursorPage<MemberCard>> attendees(
    String slug,
    String date, {
    String? next,
  });

  Future<void> report(String slug, ReportReason reason, String detail);

  /// Publishes an event. Sent again with the same [key], a UUID, it answers with
  /// the event it has already made.
  Future<CreatedEvent> create(Map<String, Object?> body, {required String key});

  /// Changes what [body] has, and leaves the rest of the event as it is.
  Future<EventDetail> update(String slug, Map<String, Object?> body);

  /// Gives the event the photo in the file at [path]. It answers with the event,
  /// as [removeCover] does.
  Future<EventDetail> setCover(String slug, String path);

  Future<EventDetail> removeCover(String slug);

  /// Calls the whole event off. It answers with the event, as the three below
  /// do, which may not list the date acted on.
  Future<EventDetail> cancel(String slug);

  Future<EventDetail> restore(String slug);

  Future<EventDetail> cancelDate(String slug, String date);

  Future<EventDetail> restoreDate(String slug, String date);

  /// Starts the event's forum thread in [forum], a forum's slug. It answers with
  /// the event, also if it has a thread already.
  Future<EventDetail> startThread(String slug, String forum);

  /// Changes what [body] has of one date: `start_time` and `end_time`, "09:00"
  /// in the event's zone, and `note`.
  Future<EventDateRow> updateDate(
    String slug,
    String date,
    Map<String, Object?> body,
  );
}

/// An event's page on the website, for sharing.
Uri eventWebUri(String slug, {String? date}) => Uri(
  scheme: 'https',
  host: 'houseplant-md.com',
  pathSegments: ['events', slug],
  queryParameters: date == null ? null : {'date': date},
);

class HttpEventsApi implements EventsApi {
  HttpEventsApi(this._api);

  final ApiService _api;

  static const _events = '/events/';

  /// For a photo of up to 10 MB on a slow connection, and for the server's work
  /// on it.
  static const _coverTimeout = Duration(seconds: 180);

  @override
  Future<EventOptions> options() async => EventOptions.fromJson(
    await _send(() => _api.get('${_events}options/'), underEvent: false),
  );

  @override
  Future<CursorPage<DateCard>> list(EventFilters filters) => _page(
    () => _api.get(
      _events,
      queryParameters: {
        'when': filters.when.name,
        'category': ?filters.category,
        'city': ?filters.city,
        'mine': ?filters.mine?.name,
      },
    ),
    DateCard.fromJson,
    underEvent: false,
  );

  @override
  Future<CursorPage<DateCard>> nextPage(String next) async {
    final url = _pageUrl(next);
    return _page(() => _api.get(url), DateCard.fromJson, underEvent: false);
  }

  @override
  Future<EventDetail> detail(String slug, {String? date}) async {
    // That address answers with the list's options, not an event.
    if (slug == 'options') {
      throw const EventFailure(FailureKind.gone, "This event isn't available.");
    }
    return EventDetail.fromJson(
      await _send(
        () => _api.get(
          _eventPath(slug),
          queryParameters: date == null ? null : {'date': date},
        ),
      ),
    );
  }

  @override
  Future<List<EventDateRow>> allUpcomingDates(String slug) => _everyPage(
    () =>
        _api.get(_events, queryParameters: {'when': 'upcoming', 'event': slug}),
    EventDateRow.fromJson,
  );

  @override
  Future<ReplyResult> reply(String slug, String date, Reply? reply) async {
    final path = _datePath(slug, date, 'attendance/');
    final data = await _send(
      () => reply == null
          ? _api.delete(path)
          : _api.put(path, data: {'status': reply.apiValue}),
    );
    final count = data['attending_count'];
    if (count is! int) {
      throw const EventFailure(FailureKind.server, _wentWrong);
    }
    return (attendingCount: count, myReply: Reply.fromApi(data['my_reply']));
  }

  @override
  Future<CursorPage<MemberCard>> attendees(
    String slug,
    String date, {
    String? next,
  }) async {
    final url = next == null
        ? _datePath(slug, date, 'attendees/')
        : _pageUrl(next);
    return _page(() => _api.get(url), MemberCard.fromJson);
  }

  @override
  Future<void> report(String slug, ReportReason reason, String detail) => _send(
    () => _api.post(
      '${_eventPath(slug)}report/',
      data: {'reason': reason.apiValue, 'detail': detail},
    ),
  );

  @override
  Future<CreatedEvent> create(
    Map<String, Object?> body, {
    required String key,
  }) async => CreatedEvent.fromJson(
    await _send(
      () => _api.post(
        _events,
        data: body,
        options: Options(headers: {'Idempotency-Key': key}),
      ),
      underEvent: false,
    ),
  );

  @override
  Future<EventDetail> update(String slug, Map<String, Object?> body) async =>
      EventDetail.fromJson(
        await _send(() => _api.patch(_eventPath(slug), data: body)),
      );

  @override
  Future<EventDetail> setCover(String slug, String path) async =>
      EventDetail.fromJson(
        await _send(
          () => _api.uploadFile(
            _coverPath(slug),
            filePath: path,
            method: 'PUT',
            sendTimeout: _coverTimeout,
            receiveTimeout: _coverTimeout,
          ),
        ),
      );

  @override
  Future<EventDetail> removeCover(String slug) async =>
      EventDetail.fromJson(await _send(() => _api.delete(_coverPath(slug))));

  @override
  Future<EventDetail> cancel(String slug) => _act('${_eventPath(slug)}cancel/');

  @override
  Future<EventDetail> restore(String slug) =>
      _act('${_eventPath(slug)}restore/');

  @override
  Future<EventDetail> cancelDate(String slug, String date) =>
      _act(_datePath(slug, date, 'cancel/'));

  @override
  Future<EventDetail> restoreDate(String slug, String date) =>
      _act(_datePath(slug, date, 'restore/'));

  @override
  Future<EventDateRow> updateDate(
    String slug,
    String date,
    Map<String, Object?> body,
  ) async => EventDateRow.fromJson(
    await _send(() => _api.patch(_datePath(slug, date, ''), data: body)),
  );

  @override
  Future<EventDetail> startThread(String slug, String forum) async =>
      EventDetail.fromJson(
        await _send(
          () => _api.post('${_eventPath(slug)}thread/', data: {'forum': forum}),
        ),
      );

  Future<EventDetail> _act(String path) async =>
      EventDetail.fromJson(await _send(() => _api.post(path)));

  /// The API's address without a trailing slash.
  String get _base => _api.baseUrl.replaceFirst(RegExp(r'/+$'), '');

  String _eventPath(String slug) => '$_events${Uri.encodeComponent(slug)}/';

  String _coverPath(String slug) => '${_eventPath(slug)}cover/';

  String _datePath(String slug, String date, String action) =>
      '${_eventPath(slug)}dates/${Uri.encodeComponent(date)}/$action';

  /// [next] when it is on our own events API. Anything else is refused before
  /// a request, which would carry the member's token.
  String _pageUrl(String next) {
    final uri = Uri.tryParse(next);
    final base = Uri.parse(_base);
    if (uri == null ||
        uri.userInfo.isNotEmpty ||
        // Dot segments are already resolved; a server may still decode this.
        uri.path.contains('%2F') ||
        uri.scheme != base.scheme ||
        uri.host != base.host ||
        uri.port != base.port ||
        !uri.path.startsWith('${base.path}$_events')) {
      throw const EventFailure(
        FailureKind.refused,
        'The next page could not be loaded.',
      );
    }
    return uri.toString();
  }

  Future<Map<String, dynamic>> _send(
    Future<Response<dynamic>> Function() request, {
    bool underEvent = true,
  }) async {
    final Response<dynamic> response;
    try {
      response = await request();
    } on ApiException catch (e) {
      throw EventFailure.fromApi(e, underEvent: underEvent);
    }
    final data = response.data;
    if (data is Map<String, dynamic>) return data;
    // Not an answer from our views (a network's sign-in page, say), so a write
    // is not confirmed.
    throw EventFailure(
      FailureKind.server,
      _wentWrong,
      status: response.statusCode,
    );
  }

  Future<CursorPage<T>> _page<T>(
    Future<Response<dynamic>> Function() request,
    T Function(Map<String, dynamic>) fromJson, {
    bool underEvent = true,
  }) async {
    final data = await _send(request, underEvent: underEvent);
    // What `CursorPage.fromJson` casts.
    if (data['results'] is! List? ||
        data['next'] is! String? ||
        data['previous'] is! String?) {
      throw const EventFailure(FailureKind.server, _wentWrong);
    }
    return CursorPage.fromJson(data, fromJson);
  }

  /// [first] and every page after it, of the events list: it answers an unknown
  /// event with no rows, so a 404 there is a bad cursor.
  Future<List<T>> _everyPage<T>(
    Future<Response<dynamic>> Function() first,
    T Function(Map<String, dynamic>) fromJson,
  ) async {
    var page = await _page(first, fromJson, underEvent: false);
    final all = [...page.items];
    while (page.next != null) {
      final url = _pageUrl(page.next!);
      page = await _page(() => _api.get(url), fromJson, underEvent: false);
      all.addAll(page.items);
    }
    return all;
  }
}

/// Override in tests with a fake [EventsApi].
final eventsApiProvider = Provider<EventsApi>(
  (ref) => HttpEventsApi(ref.watch(apiServiceProvider)),
);
