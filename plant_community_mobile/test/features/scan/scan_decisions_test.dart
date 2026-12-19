import 'package:dio/dio.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/providers.dart';
import 'package:plant_community_mobile/features/scan/capture_steps.dart';
import 'package:plant_community_mobile/features/scan/scan_decisions.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/models/plant.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';
import 'package:plant_community_mobile/shared/widgets/api_image.dart';

import '../../support/private_photo_cache.dart';

const _uid = 'user-1';
const _jobId = '11111111-2222-3333-4444-555555555555';
const _otherJob = '99999999-8888-7777-6666-555555555555';
const _pendingJob = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
const _plantUuid = '00000000-1111-2222-3333-444444444444';

ScanJob _job({bool withResult = true}) => ScanJob(
  id: _jobId,
  mode: ScanMode.diagnose,
  status: ScanJobStatus.done,
  chargedAs: 'diagnose',
  result: withResult
      ? const ScanJobResult(
          plantName: 'Monstera',
          scientificName: 'Monstera deliciosa',
          confidence: 0.9,
          description: 'A climbing aroid.',
          diagnosis: null,
        )
      : null,
  photos: const {},
  coverPhoto:
      'https://api.test/api/v1/plant-identification/scans/$_jobId/photos/whole/',
  createdAt: DateTime.utc(2026, 11, 2, 9, 30),
  decision: ScanDecision.undecided,
);

class _FakeApi extends ScanJobApi {
  _FakeApi(this.calls) : super(ApiService(baseUrl: 'https://api.test'));

  final List<String> calls;
  Object? error;
  int undecidedCalls = 0;
  int getCalls = 0;

  @override
  Future<ScanJob> get(String id) async {
    getCalls++;
    return _job();
  }

  @override
  Future<ScanJob> keep(String id) async {
    calls.add('api.keep:$id');
    if (error != null) throw error!;
    return _job();
  }

  @override
  Future<void> dismiss(String id) async {
    calls.add('api.dismiss:$id');
    if (error != null) throw error!;
  }

  @override
  Future<void> remove(String id) async {
    calls.add('api.remove:$id');
    if (error != null) throw error!;
  }

  @override
  Future<List<ScanJob>> undecided() async {
    undecidedCalls++;
    return const [];
  }
}

class _FakeStore extends FirestoreService {
  _FakeStore(this.calls);
  final List<String> calls;

  @override
  Future<void> deletePlant(String userId, String plantId) async {
    calls.add('fs.delete:$userId:$plantId');
  }
}

Plant _plant({String id = 'p1', String? imageUrl}) => Plant(
  id: id,
  name: 'Monstera',
  scientificName: 'Monstera deliciosa',
  description: '',
  care: const [],
  imageUrl: imageUrl,
  timestamp: DateTime.utc(2026, 11, 2),
);

class _OutboxApi extends ApiService {
  _OutboxApi() : super(baseUrl: 'https://api.test/api/v1');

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
  }) async => Response(
    requestOptions: RequestOptions(path: path),
    statusCode: 200,
    data: const {'applied': 0, 'rejected': []},
  );
}

class _Rig {
  _Rig({String? uid = _uid}) {
    api = _FakeApi(calls);
    db = FakeFirebaseFirestore();
    container = ProviderContainer(
      overrides: [
        scanJobApiProvider.overrideWithValue(api),
        currentUserIdProvider.overrideWith((ref) => uid),
        myPlantsOutboxProvider.overrideWithValue(
          MyPlantsOutbox(db: db, api: _OutboxApi(), uid: uid),
        ),
        privatePhotoCacheManagerProvider.overrideWithValue(photos),
      ],
    );
  }

  final calls = <String>[];
  final photos = FakePhotoCache(
    stored: [
      '$_uid|https://api.test/api/v1/plant-identification/scans/$_jobId/photos/whole/',
      '$_uid|https://api.test/api/v1/plant-identification/scans/$_jobId/photos/leaf/',
      '$_uid|https://api.test/api/v1/plant-identification/scans/$_otherJob/photos/whole/',
      '$_uid|https://api.test/api/v1/plant-identification/scans/$_pendingJob/photos/whole/',
    ],
  );
  late final _FakeApi api;
  late final FakeFirebaseFirestore db;
  late final ProviderContainer container;

  ScanDecisions get decisions => container.read(scanDecisionsProvider);

  /// The `my_plants_actions` docs written so far.
  Future<List<Map<String, dynamic>>> actions() async {
    await pumpEventQueue();
    final snap = await db
        .collection('users')
        .doc(_uid)
        .collection('my_plants_actions')
        .get();
    return [for (final d in snap.docs) d.data()];
  }

  Future<bool> wroteIdentifiedPlants() async {
    final snap = await db
        .collection('users')
        .doc(_uid)
        .collection('identified_plants')
        .get();
    return snap.docs.isNotEmpty;
  }
}

MyPlant _myPlant({
  List<HealthEntry> history = const [],
  List<PendingRescan> rescans = const [],
}) => MyPlant(
  uuid: _plantUuid,
  commonName: 'Monstera',
  scientificName: 'Monstera deliciosa',
  health: const PlantHealth(
    status: 'healthy',
    label: 'Healthy',
    source: 'scan',
    summary: '',
  ),
  addedAt: DateTime.utc(2026, 11, 2),
  healthHistory: history,
  pendingRescans: rescans,
);

/// Watches the undecided list and the job, loads both once, then runs
/// [refused] (which must throw [err]) and reports whether both reloaded.
Future<void> _expectRefusedRefreshes(
  _Rig rig,
  ApiException err,
  Future<void> Function() refused,
) async {
  rig.container.listen(undecidedScansProvider, (_, _) {});
  rig.container.listen(scanJobProvider(_jobId), (_, _) {});
  await rig.container.read(undecidedScansProvider.future);
  await rig.container.read(scanJobProvider(_jobId).future);
  expect(rig.api.undecidedCalls, 1);
  expect(rig.api.getCalls, 1);
  rig.api.error = err;
  await expectLater(refused(), throwsA(same(err)));
  await rig.container.read(undecidedScansProvider.future);
  await rig.container.read(scanJobProvider(_jobId).future);
  expect(rig.api.undecidedCalls, 2, reason: 'the list reloads');
  expect(rig.api.getCalls, 2, reason: 'the job reloads');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('undecidedScansProvider is empty while signed out', () async {
    final container = ProviderContainer(
      overrides: [currentUserIdProvider.overrideWith((ref) => null)],
    );
    addTearDown(container.dispose);
    expect(await container.read(undecidedScansProvider.future), isEmpty);
  });

  test('keep_writes_keep_scan_action_not_identified_plants', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    await rig.decisions.keep(_job());
    final actions = await rig.actions();
    expect(actions, hasLength(1));
    expect(actions.single['type'], 'keep_scan');
    expect(actions.single['payload'], {'scan': _jobId});
    expect(await rig.wroteIdentifiedPlants(), isFalse);
    expect(rig.calls, isEmpty, reason: 'no per-scan keep API call any more');
  });

  test('keep invalidates the undecided list', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    rig.container.listen(undecidedScansProvider, (_, _) {});
    await rig.container.read(undecidedScansProvider.future);
    await rig.decisions.keep(_job());
    await rig.container.read(undecidedScansProvider.future);
    expect(rig.api.undecidedCalls, 2);
  });

  test(
    'keep throws StateError without a result or a user, before any write',
    () async {
      final rig = _Rig();
      addTearDown(rig.container.dispose);
      await expectLater(
        rig.decisions.keep(_job(withResult: false)),
        throwsStateError,
      );
      final out = _Rig(uid: null);
      addTearDown(out.container.dispose);
      await expectLater(out.decisions.keep(_job()), throwsStateError);
      expect(await rig.actions(), isEmpty);
    },
  );

  test('dismiss invalidates the undecided list', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    rig.container.listen(undecidedScansProvider, (_, _) {});
    await rig.container.read(undecidedScansProvider.future);
    expect(rig.api.undecidedCalls, 1);
    await rig.decisions.dismiss(_jobId);
    await rig.container.read(undecidedScansProvider.future);
    expect(rig.calls, ['api.dismiss:$_jobId']);
    expect(rig.api.undecidedCalls, 2);
  });

  test('remove_writes_remove_action_and_evicts_linked_scan_photos', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    await rig.decisions.removePlant(
      _myPlant(
        history: [
          const HealthEntry(
            scanUuid: _jobId,
            status: 'healthy',
            summary: '',
            source: 'scan',
          ),
          const HealthEntry(status: 'healthy', summary: '', source: 'manual'),
        ],
        rescans: const [PendingRescan(scanUuid: _pendingJob)],
      ),
    );
    final actions = await rig.actions();
    expect(actions.single['type'], 'remove');
    expect(actions.single['payload'], {'plant': _plantUuid});
    // The history scan (2 photos) and the waiting re-scan (1) go; the
    // unrelated scan's photo stays.
    expect(rig.photos.removed, hasLength(3));
    expect(rig.photos.removed.join(), isNot(contains(_otherJob)));
    expect(rig.photos.stored.single, contains(_otherJob));
  });

  test('removePlant with no linked scans evicts nothing', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    await rig.decisions.removePlant(_myPlant());
    expect((await rig.actions()).single['type'], 'remove');
    expect(rig.photos.removed, isEmpty);
  });

  test('removePlant throws StateError when signed out', () async {
    final rig = _Rig(uid: null);
    addTearDown(rig.container.dispose);
    await expectLater(rig.decisions.removePlant(_myPlant()), throwsStateError);
  });

  final scanUrl =
      'https://api.test/api/v1/plant-identification/scans/$_jobId/photos/whole/';

  test(
    'removeLegacyPlant on a scan plant calls api remove then deletePlant',
    () async {
      final rig = _Rig();
      addTearDown(rig.container.dispose);
      final store = _FakeStore(rig.calls);
      final c = ProviderContainer(
        overrides: [
          scanJobApiProvider.overrideWithValue(rig.api),
          currentUserIdProvider.overrideWith((ref) => _uid),
          firestoreServiceProvider.overrideWith(() => store),
          privatePhotoCacheManagerProvider.overrideWithValue(rig.photos),
        ],
      );
      addTearDown(c.dispose);
      await c
          .read(scanDecisionsProvider)
          // ignore: deprecated_member_use_from_same_package
          .removeLegacyPlant(_plant(imageUrl: scanUrl));
      expect(rig.calls, ['api.remove:$_jobId', 'fs.delete:$_uid:p1']);
      expect(rig.photos.removed, hasLength(2));
    },
  );

  test('removeLegacyPlant on a legacy plant calls only deletePlant', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    final store = _FakeStore(rig.calls);
    final c = ProviderContainer(
      overrides: [
        scanJobApiProvider.overrideWithValue(rig.api),
        currentUserIdProvider.overrideWith((ref) => _uid),
        firestoreServiceProvider.overrideWith(() => store),
        privatePhotoCacheManagerProvider.overrideWithValue(rig.photos),
      ],
    );
    addTearDown(c.dispose);
    await c
        .read(scanDecisionsProvider)
        // ignore: deprecated_member_use_from_same_package
        .removeLegacyPlant(
          _plant(imageUrl: 'https://firebasestorage.googleapis.com/x.jpg'),
        );
    expect(rig.calls, ['fs.delete:$_uid:p1']);
    expect(rig.photos.removed, isEmpty);
  });

  test('dismiss refused with 409 refreshes the list and the job', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    await _expectRefusedRefreshes(
      rig,
      ApiException('Already kept.', statusCode: 409, code: 'already_kept'),
      () => rig.decisions.dismiss(_jobId),
    );
    expect(
      rig.photos.removed,
      isEmpty,
      reason: 'a refused dismiss erased nothing',
    );
  });

  test('dismiss evicts every cached photo of that scan, and only it', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    await rig.decisions.dismiss(_jobId);
    expect(rig.photos.removed, hasLength(2));
    expect(
      rig.photos.removed,
      everyElement(contains('/scans/$_jobId/photos/')),
    );
    expect(rig.photos.stored, hasLength(2));
    expect(rig.photos.stored.join(), contains(_otherJob));
  });
}
