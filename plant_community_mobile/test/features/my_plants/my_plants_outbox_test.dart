import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_repository.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:uuid/uuid.dart';

class _FakeApi extends ApiService {
  _FakeApi() : super(baseUrl: 'https://api.test/api/v1');

  final paths = <String>[];
  Object? error;
  Completer<void>? gate;
  int inFlight = 0;
  int maxInFlight = 0;

  @override
  void setAuthToken(String? token) {}

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    void Function(int sent, int total)? onSendProgress,
    Duration? receiveTimeout,
  }) async {
    paths.add(path);
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      if (gate != null) await gate!.future;
      if (error != null) throw error!;
    } finally {
      inFlight--;
    }
    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: const {'applied': 0, 'rejected': []},
    );
  }
}

ActionDoc _rejected(String id, String reason) => ActionDoc(
  id: id,
  type: 'remove',
  payload: const {'plant': 'p1'},
  clientTs: DateTime.utc(2026, 12, 18),
  status: 'rejected',
  reason: reason,
  pendingWrite: false,
);

void main() {
  late FakeFirebaseFirestore db;
  late _FakeApi api;
  late MyPlantsOutbox outbox;

  CollectionReference<Map<String, dynamic>> actions() =>
      db.collection('users').doc('u1').collection('my_plants_actions');

  setUp(() {
    db = FakeFirebaseFirestore();
    api = _FakeApi();
    outbox = MyPlantsOutbox(db: db, api: api, uid: 'u1');
  });

  test('outbox_doc_matches_rules_shape', () async {
    await outbox.logCare('p1', CareType.watering);
    await pumpEventQueue();
    final docs = (await actions().get()).docs;
    expect(docs, hasLength(1));
    final data = docs.single.data();
    expect(data.keys.toSet(), {'type', 'payload', 'client_ts'});
    expect(data['client_ts'], isA<Timestamp>());
    expect(data['type'], 'log_care');
    expect(data['payload'], {'plant': 'p1', 'activity': 'watering'});
    expect(Uuid.isValidUUID(fromString: docs.single.id), isTrue);
    expect(api.paths, [MyPlantsOutbox.flushPath]);
  });

  test('each method writes its type and payload, omitting nulls', () async {
    await outbox.setSchedule('p1', wateringDays: 4);
    await outbox.setHealth('p1', 'fair');
    await outbox.edit('p1', notes: 'hi');
    await outbox.remove('p2');
    await outbox.keepScan('s1');
    await pumpEventQueue();
    final byType = {
      for (final d in (await actions().get()).docs)
        d.data()['type'] as String: d.data()['payload'],
    };
    expect(byType, {
      'set_schedule': {'plant': 'p1', 'watering_days': 4},
      'set_health': {'plant': 'p1', 'status': 'fair'},
      'edit': {'plant': 'p1', 'notes': 'hi'},
      'remove': {'plant': 'p2'},
      'keep_scan': {'scan': 's1'},
    });
  });

  test('writing while signed out throws', () {
    final signedOut = MyPlantsOutbox(db: db, api: api, uid: null);
    expect(() => signedOut.remove('p1'), throwsStateError);
  });

  test('flush_swallows_503_and_network_errors', () async {
    api.error = ApiException('down', statusCode: 503);
    await expectLater(outbox.flush(), completes);
    api.error = DioException.connectionError(
      requestOptions: RequestOptions(path: MyPlantsOutbox.flushPath),
      reason: 'offline',
    );
    await expectLater(outbox.flush(), completes);
    api.error = StateError('anything');
    await expectLater(outbox.flush(), completes);
    expect(api.paths, hasLength(3));
  });

  test('flush_path_is_the_mounted_api_route', () {
    // The router is mounted under calendar/api/ (backend test
    // test_my_plants_api.py::test_flush_route_matches_phone_constant guards
    // the server side). The old /calendar/my-plants/... path fell through to
    // Wagtail and got a CSRF 403 on every flush.
    expect(MyPlantsOutbox.flushPath, '/calendar/api/my-plants/actions/flush/');
  });

  group('flush failure logging', () {
    late List<String?> logs;
    late DebugPrintCallback original;

    setUp(() {
      logs = [];
      original = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) => logs.add(message);
    });
    tearDown(() => debugPrint = original);

    test('a 4xx other than 429 is logged with its status code', () async {
      api.error = ApiException('forbidden', statusCode: 403);
      await outbox.flush();
      expect(logs, hasLength(1));
      expect(logs.single, contains('[MY_PLANTS]'));
      expect(logs.single, contains('403'));
      expect(logs.single, isNot(contains('forbidden')));
    });

    test('503, 429 and offline stay silent', () async {
      api.error = ApiException('down', statusCode: 503);
      await outbox.flush();
      api.error = ApiException('slow down', statusCode: 429);
      await outbox.flush();
      api.error = DioException.connectionError(
        requestOptions: RequestOptions(path: MyPlantsOutbox.flushPath),
        reason: 'offline',
      );
      await outbox.flush();
      expect(logs, isEmpty);
    });
  });

  test('flush_not_reentrant', () async {
    api.gate = Completer<void>();
    final first = outbox.flush();
    // Called while one is in flight: not concurrent, but not lost either.
    await outbox.flush();
    await outbox.flush();
    expect(api.paths, hasLength(1));
    expect(api.maxInFlight, 1);
    api.gate!.complete();
    await first;
    expect(api.paths, hasLength(2), reason: 'exactly one more flush');
    expect(api.maxInFlight, 1);
    await outbox.flush();
    expect(api.paths, hasLength(3));
  });

  group('rejections', () {
    test('unseenRejections lists rejected docs not seen yet', () {
      final applied = ActionDoc(
        id: 'ok',
        type: 'remove',
        payload: const {'plant': 'p1'},
        status: 'applied',
        pendingWrite: false,
      );
      final notices = unseenRejections(
        [_rejected('a1', 'plant_gone'), applied, _rejected('a2', 'error')],
        {'a2'},
      );
      expect(notices.map((n) => n.actionId), ['a1']);
      expect(notices.single.type, 'remove');
      expect(notices.single.reason, 'plant_gone');
    });

    test('withSeenRejection keeps only the last 200 seen ids', () {
      final ids = withSeenRejection([
        for (var i = 0; i < 200; i++) 'old$i',
      ], 'new');
      expect(ids, hasLength(200));
      expect(ids.last, 'new');
      expect(ids.first, 'old1');
      expect(withSeenRejection(ids, 'new'), same(ids), reason: 'once');
    });

    test('copy for each reason', () {
      String msg(String r) =>
          RejectionNotice(actionId: 'a', type: 'remove', reason: r).message;
      expect(msg('plant_gone'), 'That plant was already removed.');
      expect(
        msg('not_undecided'),
        'That scan was already decided on another device.',
      );
      expect(msg('scan_not_found'), 'That scan is no longer available.');
      expect(msg('error'), "A change couldn't be saved. Try again.");
    });
  });
}
