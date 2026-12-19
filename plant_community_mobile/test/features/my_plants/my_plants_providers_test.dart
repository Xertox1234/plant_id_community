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
