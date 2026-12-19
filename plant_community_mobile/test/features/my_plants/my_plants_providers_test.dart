import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/providers.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';

class _FakeApi extends ApiService {
  _FakeApi() : super(baseUrl: 'https://api.test/api/v1');

  int flushes = 0;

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
    flushes++;
    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer container(
    FakeFirebaseFirestore db,
    String? uid,
    _FakeApi api,
  ) {
    final c = ProviderContainer(
      overrides: [
        firebaseFirestoreProvider.overrideWithValue(db),
        currentUserIdProvider.overrideWithValue(uid),
        apiServiceProvider.overrideWithValue(api),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  test('myPlantsProvider overlays pending actions and flushes', () async {
    final db = FakeFirebaseFirestore();
    final user = db.collection('users').doc('u1');
    await user.collection('my_plants').doc('p1').set({
      'common_name': 'Fern',
      'added_at': '2026-01-01T00:00:00Z',
    });
    await user.collection('my_plants').doc('p2').set({
      'common_name': 'Pothos',
      'added_at': '2026-02-01T00:00:00Z',
    });
    await user.collection('my_plants_actions').doc('a1').set({
      'type': 'remove',
      'payload': {'plant': 'p2'},
      'client_ts': Timestamp.fromDate(DateTime.utc(2026, 12, 18)),
    });
    final api = _FakeApi();
    final c = container(db, 'u1', api);
    c.listen(myPlantsProvider, (_, _) {});
    await pumpEventQueue();

    final view = c.read(myPlantsProvider).requireValue;
    expect(view.$1.map((p) => p.uuid), ['p1']);
    expect(view.hasPending, isTrue);
    expect(c.read(myPlantProvider('p1'))?.commonName, 'Fern');
    expect(c.read(myPlantProvider('p2')), isNull);
    // The first server (non-cache) outbox snapshot is a flush trigger.
    expect(api.flushes, 1);
  });

  test('applied actions hold until the mirror catches up', () async {
    final db = FakeFirebaseFirestore();
    final user = db.collection('users').doc('u1');
    final plants = user.collection('my_plants');
    final actions = user.collection('my_plants_actions');
    await plants.doc('p1').set({
      'common_name': 'Fern',
      'added_at': '2026-02-01T00:00:00Z',
      'mirrored_at': '2026-12-18T09:00:00+00:00',
      'health': {'status': 'healthy', 'label': 'Healthy', 'source': 'default'},
      'next_tasks': [
        {'task_type': 'watering', 'scheduled_date': '2026-12-17T09:00:00Z'},
      ],
    });
    await plants.doc('p2').set({
      'common_name': 'Pothos',
      'added_at': '2026-01-01T00:00:00Z',
      'mirrored_at': '2026-12-18T09:00:00+00:00',
    });
    Timestamp ts(int m) =>
        Timestamp.fromDate(DateTime.utc(2026, 12, 18, 10, m));
    await actions.doc('a1').set({
      'type': 'remove',
      'payload': {'plant': 'p2'},
      'client_ts': ts(0),
    });
    await actions.doc('a2').set({
      'type': 'set_health',
      'payload': {'plant': 'p1', 'status': 'struggling'},
      'client_ts': ts(1),
    });
    await actions.doc('a3').set({
      'type': 'log_care',
      'payload': {'plant': 'p1', 'activity': 'watering'},
      'client_ts': ts(2),
    });
    final c = container(db, 'u1', _FakeApi());
    c.listen(myPlantsProvider, (_, _) {});
    await pumpEventQueue();

    void expectOverlaid() {
      final view = c.read(myPlantsProvider).requireValue;
      expect(view.$1.map((p) => p.uuid), ['p1']);
      final fern = view.$1.single;
      expect(fern.health.status, 'struggling');
      expect(fern.nextTasks.single.awaitingServer, isTrue);
      expect(fern.recentCare, hasLength(1));
    }

    expectOverlaid();
    expect(c.read(myPlantsProvider).requireValue.hasPending, isTrue);

    // The server applies and deletes the docs; the mirror lags behind.
    for (final id in ['a1', 'a2', 'a3']) {
      await actions.doc(id).delete();
    }
    await pumpEventQueue();
    expectOverlaid();
    expect(c.read(myPlantsProvider).requireValue.hasPending, isFalse);
    expect(c.read(dueCareProvider), isEmpty, reason: 'no duplicate log');

    // The mirror catches up.
    await plants.doc('p2').delete();
    await plants.doc('p1').set({
      'common_name': 'Fern',
      'added_at': '2026-02-01T00:00:00Z',
      'mirrored_at': '2026-12-18T10:00:05+00:00',
      'health': {
        'status': 'struggling',
        'label': 'Struggling',
        'source': 'manual',
      },
      'next_tasks': [
        {'task_type': 'watering', 'scheduled_date': '2026-12-25T10:02:00Z'},
      ],
      'recent_care': [
        {
          'uuid': 'log1',
          'activity_type': 'watering',
          'log_date': '2026-12-18T10:02:00Z',
        },
      ],
    });
    await pumpEventQueue();

    expect(c.read(heldActionsProvider), isEmpty);
    final fern = c.read(myPlantsProvider).requireValue.$1.single;
    expect(fern.health.status, 'struggling');
    expect(fern.nextTasks.single.awaitingServer, isFalse);
    expect(fern.nextTasks.single.due, DateTime.utc(2026, 12, 25, 10, 2));
    expect(fern.recentCare.map((e) => e.uuid), ['log1']);
  });

  test('signed out: empty and nothing pending', () async {
    final c = container(FakeFirebaseFirestore(), null, _FakeApi());
    c.listen(myPlantsProvider, (_, _) {});
    await pumpEventQueue();
    final view = c.read(myPlantsProvider).requireValue;
    expect(view.$1, isEmpty);
    expect(view.hasPending, isFalse);
    expect(c.read(dueCareProvider), isEmpty);
  });
}
