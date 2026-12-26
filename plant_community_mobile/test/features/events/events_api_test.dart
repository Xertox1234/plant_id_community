import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/event_errors.dart';
import 'package:plant_community_mobile/services/api_service.dart';

import 'support/fake_events_api.dart';

/// Answers in place of the server, so the real client maps the errors.
class _Server implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  int status = 200;
  Object? body = const <String, Object?>{};

  /// Answers for successive requests, before [body].
  final List<Object?> pages = [];
  DioExceptionType? failure;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (failure != null) {
      throw DioException(requestOptions: options, type: failure!);
    }
    return ResponseBody.fromString(
      jsonEncode(pages.isEmpty ? body : pages.removeAt(0)),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}

  String get asked => '${requests.last.method} ${requests.last.uri}';
}

const _root = 'http://api.test/api/v1';

void main() {
  late _Server server;
  late HttpEventsApi api;
  late DebugPrintCallback originalDebugPrint;

  HttpEventsApi apiAt(String baseUrl) {
    final service = ApiService(baseUrl: baseUrl, authToken: 'jwt');
    service.dioForTesting.httpClientAdapter = server;
    return HttpEventsApi(service);
  }

  setUp(() {
    originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    server = _Server();
    api = apiAt(_root);
  });

  tearDown(() => debugPrint = originalDebugPrint);

  Future<EventFailure> failureOf(Future<Object?> call) async {
    try {
      await call;
    } on EventFailure catch (e) {
      return e;
    }
    fail('no EventFailure');
  }

  test('list_sends_the_filters', () async {
    server.body = {'results': <Object>[], 'next': null};
    await api.list(const EventFilters());
    expect(server.asked, 'GET $_root/events/?when=upcoming');

    await api.list(
      const EventFilters(
        when: EventsWhen.past,
        category: 'market',
        city: 'CA|AB|calgary',
        mine: MineFilter.attending,
      ),
    );
    expect(server.requests.last.uri.queryParameters, {
      'when': 'past',
      'category': 'market',
      'city': 'CA|AB|calgary',
      'mine': 'attending',
    });
  });

  test('the_next_page_is_asked_for_as_given', () async {
    server.body = {
      'results': [
        {'uuid': 'd1'},
      ],
      'next': '$_root/events/?cursor=two',
    };
    final first = await api.list(const EventFilters());
    expect(first.items.single.uuid, 'd1');

    await api.nextPage(first.next!);
    expect(server.asked, 'GET $_root/events/?cursor=two');
  });

  test('a_foreign_next_page_is_refused', () async {
    for (final next in [
      'https://api.test/api/v1/events/?cursor=x',
      'http://evil.test/api/v1/events/?cursor=x',
      'http://api.test:81/api/v1/events/?cursor=x',
      'http://api.test/api/v1/users/?cursor=x',
      'http://api.test/api/v1/events/../users/',
      'http://api.test/api/v1/events/%2e%2e/users/',
      'http://api.test/api/v1/events/%2E%2E%2Fusers/',
      'http://api.test/api/v1/events/..%2fusers/',
      'http://someone@api.test/api/v1/events/?cursor=x',
      '/api/v1/events/?cursor=x',
      'http://[',
    ]) {
      final failure = await failureOf(api.nextPage(next));
      expect(failure.kind, FailureKind.refused, reason: next);
    }
    expect(server.requests, isEmpty);
  });

  test('detail_names_the_date', () async {
    await api.detail('swap-ab12cd');
    expect(server.asked, 'GET $_root/events/swap-ab12cd/');
    await api.detail('swap-ab12cd', date: 'd1');
    expect(server.asked, 'GET $_root/events/swap-ab12cd/?date=d1');
  });

  test('the_options_address_is_not_an_event', () async {
    final failure = await failureOf(api.detail('options'));
    expect(failure.kind, FailureKind.gone);
    expect(server.requests, isEmpty);

    await api.options();
    expect(server.asked, 'GET $_root/events/options/');
  });

  test('all_upcoming_dates_follows_every_page', () async {
    server.pages.addAll([
      {
        'results': [
          {'uuid': 'd1'},
        ],
        'next': '$_root/events/?cursor=two',
      },
      {
        'results': [
          {'uuid': 'd2'},
        ],
        'next': null,
      },
    ]);
    final rows = await api.allUpcomingDates('swap-ab12cd');

    expect(rows.map((r) => r.uuid), ['d1', 'd2']);
    expect(
      server.requests.first.uri.toString(),
      '$_root/events/?when=upcoming&event=swap-ab12cd',
    );
  });

  test('attendees_asks_for_one_page_at_a_time', () async {
    const path = '$_root/events/swap-ab12cd/dates/d1/attendees/';
    server.body = {
      'results': [
        {'username': 'fern', 'avatar_url': 'http://api.test/f.png'},
      ],
      'next': '$path?cursor=two',
    };
    final first = await api.attendees('swap-ab12cd', 'd1');

    expect(server.requests, hasLength(1));
    expect(server.asked, 'GET $path');
    expect(first.items.single.username, 'fern');
    expect(first.items.single.avatarUrl, 'http://api.test/f.png');

    await api.attendees('swap-ab12cd', 'd1', next: first.next);
    expect(server.requests, hasLength(2));
    expect(server.asked, 'GET $path?cursor=two');
  });

  test('a_foreign_next_attendees_page_is_refused', () async {
    for (final next in [
      'http://evil.test/api/v1/events/swap-ab12cd/dates/d1/attendees/',
      'http://api.test/api/v1/users/',
    ]) {
      final failure = await failureOf(
        api.attendees('swap-ab12cd', 'd1', next: next),
      );
      expect(failure.kind, FailureKind.refused, reason: next);
    }
    expect(server.requests, isEmpty);
  });

  test('replying_puts_the_status', () async {
    server.body = {'attending_count': 5, 'my_reply': 'not_attending'};
    final result = await api.reply('swap-ab12cd', 'd1', Reply.notAttending);

    expect(server.asked, 'PUT $_root/events/swap-ab12cd/dates/d1/attendance/');
    expect(server.requests.last.data, {'status': 'not_attending'});
    expect(result.attendingCount, 5);
    expect(result.myReply, Reply.notAttending);
  });

  test('withdrawing_sends_delete', () async {
    server.body = {'attending_count': 4, 'my_reply': null};
    final result = await api.reply('swap-ab12cd', 'd1', null);

    expect(
      server.asked,
      'DELETE $_root/events/swap-ab12cd/dates/d1/attendance/',
    );
    expect(result.myReply, isNull);
  });

  test('report_posts_the_reason', () async {
    server.body = {'reported': true};
    await api.report('swap-ab12cd', ReportReason.wrongInfo, 'Moved');

    expect(server.asked, 'POST $_root/events/swap-ab12cd/report/');
    expect(server.requests.last.data, {
      'reason': 'wrong_info',
      'detail': 'Moved',
    });
  });

  test('share_addresses', () {
    expect(
      eventWebUri('swap-ab12cd').toString(),
      'https://houseplant-md.com/events/swap-ab12cd',
    );
    expect(
      eventWebUri('swap-ab12cd', date: 'd1').toString(),
      'https://houseplant-md.com/events/swap-ab12cd?date=d1',
    );
  });

  test('a_404_is_gone', () async {
    server
      ..status = 404
      ..body = {'message': 'Not found.', 'code': 'not_found'};
    for (final call in [
      () => api.detail('swap-ab12cd'),
      () => api.reply('swap-ab12cd', 'd1', Reply.attending),
      () => api.attendees('swap-ab12cd', 'd1'),
      () => api.report('swap-ab12cd', ReportReason.spam, ''),
    ]) {
      final failure = await failureOf(call());
      expect(failure.kind, FailureKind.gone);
      expect(failure.status, 404);
      expect(failure.message, "This event isn't available.");
    }
    // A list names no event: a 404 there is a bad cursor.
    for (final call in [
      () => api.options(),
      () => api.list(const EventFilters()),
      () => api.nextPage('$_root/events/?cursor=x'),
      () => api.allUpcomingDates('swap-ab12cd'),
    ]) {
      expect((await failureOf(call())).kind, FailureKind.refused);
    }
  });

  test('a_timeout_is_offline_and_unconfirmed', () async {
    for (final type in [
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
      DioExceptionType.connectionError,
      DioExceptionType.unknown,
    ]) {
      server.failure = type;
      final failure = await failureOf(api.reply('s', 'd1', Reply.attending));
      expect(failure.kind, FailureKind.offline, reason: '$type');
      expect(failure.status, isNull);
      expect(failure.isUnconfirmed, isTrue);
      expect(failure.message, 'Check your connection and try again.');
    }
  });

  test('each_status_has_its_kind', () async {
    Future<EventFailure> at(int status, Map<String, Object?> body) {
      server
        ..status = status
        ..body = body;
      return failureOf(api.reply('s', 'd1', Reply.attending));
    }

    final server500 = await at(500, {'message': 'boom'});
    expect(server500.kind, FailureKind.server);
    expect(server500.isUnconfirmed, isTrue);
    expect(server500.message, 'Something went wrong. Try again.');

    final limited = await at(429, {'code': 'daily_limit'});
    expect(limited.kind, FailureKind.rateLimited);
    expect(limited.code, 'daily_limit');
    expect(limited.message, 'Too many requests. Try again later.');
    expect(limited.isUnconfirmed, isFalse);

    final refused = await at(409, {
      'message': 'This date is over.',
      'code': 'date_over',
    });
    expect(refused.kind, FailureKind.refused);
    expect(refused.status, 409);
    expect(refused.code, 'date_over');
    expect(refused.message, 'This date is over.');
    expect(refused.isUnconfirmed, isFalse);
  });

  test('an_answer_that_is_not_ours_is_unconfirmed', () async {
    server.body = 'Sign in to this network';
    final failure = await failureOf(api.reply('s', 'd1', Reply.attending));
    expect(failure.kind, FailureKind.server);
  });

  test('a_page_that_is_not_ours_is_never_shown', () async {
    server
      ..status = 403
      ..body = '<html>Blocked by the firewall</html>';
    final failure = await failureOf(api.reply('s', 'd1', Reply.attending));
    expect(failure.kind, FailureKind.refused);
    expect(failure.message, 'Something went wrong. Try again.');
    // Not our refusal, so none of what a 403 of ours would say.
    expect(isForbidden(failure), isFalse);
    for (final text in [
      publishErrorText(failure),
      saveErrorText(failure),
      hostActionErrorText(failure),
      hostActionRefusal(failure, HostAct.cancel, 'Saturday'),
    ]) {
      expect(text, 'Something went wrong. Try again.');
    }
  });

  test('a_page_of_the_wrong_shape_is_a_server_failure', () async {
    for (final body in [
      {'results': 'x', 'next': null},
      {'results': <Object>[], 'next': 5},
      {'results': <Object>[], 'previous': 5},
    ]) {
      server.body = body;
      for (final call in [
        () => api.list(const EventFilters()),
        () => api.nextPage('$_root/events/?cursor=x'),
        () => api.attendees('s', 'd1'),
        () => api.allUpcomingDates('s'),
      ]) {
        final failure = await failureOf(call());
        expect(failure.kind, FailureKind.server, reason: '$body');
        expect(failure.message, 'Something went wrong. Try again.');
      }
    }
  });

  test('a_reply_answer_without_a_count_is_unconfirmed', () async {
    for (final body in [
      {'my_reply': 'attending'},
      {'attending_count': '5', 'my_reply': 'attending'},
    ]) {
      server.body = body;
      final failure = await failureOf(api.reply('s', 'd1', Reply.attending));
      expect(failure.kind, FailureKind.server, reason: '$body');
      expect(failure.isUnconfirmed, isTrue);
    }
  });

  test('a_trailing_slash_on_the_base_address_changes_nothing', () async {
    final slashed = apiAt('$_root/');
    server.body = {'results': <Object>[], 'next': null};

    await slashed.nextPage('$_root/events/?cursor=two');
    expect(server.asked, 'GET $_root/events/?cursor=two');
  });

  test('nested_errors_become_dotted_names', () async {
    server
      ..status = 400
      ..body = {
        'message': 'Check the form.',
        'errors': {
          'repeat': {
            'until': ['x'],
          },
          'title': ['Give it a name.', 'second'],
          'detail': 'The whole request.',
        },
      };
    final failure = await failureOf(api.report('s', ReportReason.other, ''));

    expect(failure.fields, {'repeat.until': 'x', 'title': 'Give it a name.'});
  });

  test('the_fake_holds_fails_and_records', () async {
    final fake = FakeEventsApi()..failures['reply'] = StateError('down');
    final held = fake.hold('list');
    var answered = false;
    final list = fake.list(const EventFilters()).then((page) {
      answered = true;
      return page;
    });
    await pumpEventQueue();
    expect(answered, isFalse);
    held.complete();
    expect((await list).items, isEmpty);

    await expectLater(fake.reply('s', 'd1', null), throwsStateError);
    expect(fake.callsTo('reply').single.args, ['s', 'd1', null]);
    expect(fake.calls.map((c) => c.method), ['list', 'reply']);
  });

  test('create_sends_the_key_and_reads_the_thread_error', () async {
    server.body = {
      'slug': 'swap',
      'title': 'Swap',
      'thread_error': {'code': 'locked', 'message': 'That forum is closed.'},
    };
    final created = await api.create({'title': 'Swap'}, key: 'k1');
    expect(server.asked, 'POST $_root/events/');
    expect(server.requests.last.data, {'title': 'Swap'});
    expect(server.requests.last.headers['Idempotency-Key'], 'k1');
    expect(created.event.slug, 'swap');
    expect(created.threadError?.code, 'locked');
    expect(created.threadError?.message, 'That forum is closed.');

    server.body = {'slug': 'swap', 'thread_error': null};
    expect((await api.create({}, key: 'k2')).threadError, isNull);
  });

  test('create_names_the_inputs_that_were_refused', () async {
    server
      ..status = 400
      ..body = {
        'message': 'Pick a later date.',
        'code': 'invalid',
        'field': 'start_date',
        'errors': {
          'start_date': ['Pick a later date.'],
        },
      };
    final failure = await failureOf(api.create({}, key: 'k1'));
    expect(failure.fields, {'start_date': 'Pick a later date.'});
    expect(failure.isUnconfirmed, isFalse);
  });

  test('update_sends_only_the_body', () async {
    server.body = {'slug': 'swap', 'title': 'New'};
    final event = await api.update('swap', {'title': 'New'});
    expect(server.asked, 'PATCH $_root/events/swap/');
    expect(server.requests.last.data, {'title': 'New'});
    expect(event.title, 'New');
  });

  test('hosts_cancel_and_restore_by_post', () async {
    server.body = {'slug': 'swap', 'status': 'cancelled', 'can_restore': true};
    for (final (call, path) in [
      (() => api.cancel('swap'), 'swap/cancel/'),
      (() => api.restore('swap'), 'swap/restore/'),
      (() => api.cancelDate('swap', 'd1'), 'swap/dates/d1/cancel/'),
      (() => api.restoreDate('swap', 'd1'), 'swap/dates/d1/restore/'),
    ]) {
      final event = await call();
      expect(server.asked, 'POST $_root/events/$path');
      expect(event.status, EventStatus.cancelled);
      expect(event.canRestore, isTrue);
    }
  });

  test('start_thread_posts_the_forum', () async {
    server.body = {
      'slug': 'swap-ab12cd',
      'discussion': {'state': 'pending'},
    };
    final event = await api.startThread('swap-ab12cd', 'local-meetups');
    expect(server.asked, 'POST $_root/events/swap-ab12cd/thread/');
    expect(server.requests.last.data, {'forum': 'local-meetups'});
    expect(event.discussion?.state, DiscussionState.pending);
  });

  test('update_date_answers_with_that_date', () async {
    server.body = {
      'uuid': 'd1',
      'starts_at': '2026-12-26T17:00:00Z',
      'ends_at': '2026-12-26T21:00:00Z',
      'local_start': '2026-12-26T10:00',
      'note': 'Indoors',
    };
    final row = await api.updateDate('swap', 'd1', {'start_time': '10:00'});
    expect(server.asked, 'PATCH $_root/events/swap/dates/d1/');
    expect(server.requests.last.data, {'start_time': '10:00'});
    expect((row.uuid, row.note), ('d1', 'Indoors'));
    expect(row.localStart, '2026-12-26T10:00');
  });
}
