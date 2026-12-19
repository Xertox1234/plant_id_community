import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/scan/capture_steps.dart';
import 'package:plant_community_mobile/features/scan/scan_decisions.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';
import 'package:plant_community_mobile/shared/widgets/api_image.dart';

import '../../support/private_photo_cache.dart';

const _uid = 'user-1';
const _jobId = '11111111-2222-3333-4444-555555555555';
const _otherJob = '99999999-8888-7777-6666-555555555555';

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

class _Rig {
  _Rig({String? uid = _uid}) {
    api = _FakeApi(calls);
    container = ProviderContainer(
      overrides: [
        scanJobApiProvider.overrideWithValue(api),
        currentUserIdProvider.overrideWith((ref) => uid),
        firebaseFirestoreProvider.overrideWithValue(firestore),
        apiServiceProvider.overrideWithValue(
          ApiService(baseUrl: 'https://api.test/api/v1'),
        ),
        myPlantsActionWriterProvider.overrideWithValue((uid, id, data) async {
          written.add((uid, id, data));
        }),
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
    ],
  );
  final firestore = FakeFirebaseFirestore();
  final written = <(String, String, Map<String, Object>)>[];
  late final _FakeApi api;
  late final ProviderContainer container;

  ScanDecisions get decisions => container.read(scanDecisionsProvider);
}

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

  test('keep does not write identified_plants', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    await rig.decisions.keep(_job());
    expect(rig.calls, ['api.keep:$_jobId']);
    final saved = await rig.firestore
        .collection('users')
        .doc(_uid)
        .collection('identified_plants')
        .get();
    expect(saved.docs, isEmpty);
    expect(rig.written, isEmpty, reason: 'online keep queues nothing');
  });

  test('keep offline queues keep_scan and returns normally', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    rig.api.error = ApiException('offline', connectivity: true);
    await rig.decisions.keep(_job());
    expect(rig.calls, ['api.keep:$_jobId']);
    final (uid, id, data) = rig.written.single;
    expect(uid, _uid);
    expect(id, isNotEmpty);
    expect(data['type'], 'keep_scan');
    expect(data['payload'], {'scan': _jobId});
    expect(data['client_ts'], isA<Timestamp>());
  });

  test('keep fails without queueing when the server refuses it', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    final err = ApiException('offline', statusCode: 500);
    rig.api.error = err;
    await expectLater(rig.decisions.keep(_job()), throwsA(same(err)));
    expect(rig.calls, ['api.keep:$_jobId']);
    expect(rig.written, isEmpty);
  });

  test(
    'keep throws StateError without a result or a user, before any call',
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
      expect(rig.calls, isEmpty);
      expect(out.calls, isEmpty);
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

  test('keep refused with 404 refreshes the list and the job', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    await _expectRefusedRefreshes(
      rig,
      ApiException('Not found.', statusCode: 404),
      () => rig.decisions.keep(_job()),
    );
    expect(rig.calls, ['api.keep:$_jobId']);
    expect(rig.written, isEmpty);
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

  test('keep failing with 500 does not reload the job', () async {
    final rig = _Rig();
    addTearDown(rig.container.dispose);
    rig.container.listen(scanJobProvider(_jobId), (_, _) {});
    await rig.container.read(scanJobProvider(_jobId).future);
    final err = ApiException('boom', statusCode: 500);
    rig.api.error = err;
    await expectLater(rig.decisions.keep(_job()), throwsA(same(err)));
    await rig.container.read(scanJobProvider(_jobId).future);
    expect(rig.api.getCalls, 1);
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
    expect(rig.photos.stored.single, contains(_otherJob));
  });
}
