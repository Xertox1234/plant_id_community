import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/my_plants_constants.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';

import '../../garden/support/garden_test_support.dart';

const uid = 'user-1';
const monsteraId = '3f0c1d2e-4b5a-4c6d-8e7f-9a0b1c2d3e4f';
const pothosId = '7a8b9c0d-1e2f-4a3b-8c4d-5e6f7a8b9c0d';

/// A mirror document as `mirror_document` writes it: the
/// `MyPlantDetailSerializer` output (DRF dates as ISO strings with offset)
/// plus `schema`, `mirrored_at` and `applied_actions`.
Map<String, dynamic> mirrorDoc({
  String uuid = monsteraId,
  String commonName = 'Monstera',
  String scientificName = 'Monstera deliciosa',
  String? photoUrl =
      'https://api.houseplant-md.com/api/v1/plant-identification/scans/'
      '0b1c2d3e-4f5a-4b6c-9d7e-8f9a0b1c2d3e/photos/whole/',
  String addedAt = '2026-11-02T09:30:12.418230-07:00',
  String mirroredAt = '2026-12-18T16:00:00.000000+00:00',
  List<Map<String, dynamic>>? nextTasks,
  List<Map<String, dynamic>>? recentCare,
  List<Map<String, dynamic>>? pendingRescans,
  int? wateringDays = 7,
  int? fertilizingDays = 30,
  bool withConditions = true,
  int schema = 1,
  List<String> appliedActions = const [],
}) => {
  'uuid': uuid,
  'common_name': commonName,
  'scientific_name': scientificName,
  'photo_url': photoUrl,
  'health': {
    'status': 'fair',
    'label': 'Needs attention',
    'source': 'scan',
    'summary': 'Leaf spot',
    'updated_at': '2026-12-10T18:04:51.000000-07:00',
  },
  'next_tasks':
      nextTasks ??
      [
        {
          'task_type': 'watering',
          'scheduled_date': '2026-12-20T17:00:00-07:00',
        },
        {
          'task_type': 'fertilizing',
          'scheduled_date': '2027-01-05T17:00:00-07:00',
        },
      ],
  'added_at': addedAt,
  'notes': 'By the east window.',
  'care': {
    'watering_days': wateringDays,
    'fertilizing_days': fertilizingDays,
    'reminders_enabled': true,
    'edited_by_owner': false,
    'suggested': {'watering_days': 7, 'fertilizing_days': 30},
  },
  'conditions': withConditions
      ? {
          'light': 'Bright indirect',
          'temp_min_c': 18,
          'temp_max_c': 27,
          'humidity_min': 50,
          'humidity_max': 70,
        }
      : null,
  'recent_care':
      recentCare ??
      [
        {
          'uuid': '9e8d7c6b-5a4f-4e3d-8c2b-1a0f9e8d7c6b',
          'activity_type': 'watering',
          'notes': '',
          'log_date': '2026-12-13T08:15:00-07:00',
        },
      ],
  'health_history': [
    {
      'scan_uuid': '0b1c2d3e-4f5a-4b6c-9d7e-8f9a0b1c2d3e',
      'finished_at': '2026-12-10T18:04:51-07:00',
      'status': 'fair',
      'label': 'Needs attention',
      'summary': 'Leaf spot',
      'source': 'scan',
    },
    {
      'scan_uuid': null,
      'finished_at': '2026-11-20T10:00:00-07:00',
      'status': 'healthy',
      'summary': '',
      'source': 'manual',
    },
  ],
  'pending_rescans': pendingRescans ?? [],
  'schema': schema,
  'mirrored_at': mirroredAt,
  'applied_actions': appliedActions,
};

/// [RecordingApiService] whose POSTs fail as offline while [offline] is set,
/// and with a 503 while [busy] is set.
class FlushApi extends RecordingApiService {
  FlushApi()
    : super({
        'POST $myPlantsFlushPath': {'applied': 1, 'rejected': []},
      });

  bool offline = false;
  bool busy = false;

  int get flushes =>
      requests.where((r) => r.$1 == 'POST' && r.$2 == myPlantsFlushPath).length;

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    void Function(int sent, int total)? onSendProgress,
    Duration? receiveTimeout,
  }) {
    if (offline) {
      requests.add(('POST', path, data, queryParameters));
      throw ApiException('offline', connectivity: true);
    }
    if (busy) {
      requests.add(('POST', path, data, queryParameters));
      throw ApiException('busy', statusCode: 503);
    }
    return super.post(path, data: data, queryParameters: queryParameters);
  }
}

/// A signed-in user's My Plants on a fake Firestore, a fake flush endpoint
/// and a settable phone clock.
class Harness {
  Harness({
    FakeFirebaseFirestore? firestore,
    DateTime? now,
    ActionDocWriter? writer,
  }) : firestore = firestore ?? FakeFirebaseFirestore(),
       clock = now ?? DateTime.utc(2026, 12, 18, 16) {
    container = ProviderContainer(
      overrides: [
        firebaseFirestoreProvider.overrideWithValue(this.firestore),
        currentUserIdProvider.overrideWithValue(uid),
        apiServiceProvider.overrideWithValue(api),
        myPlantsClockProvider.overrideWithValue(() => clock),
        if (writer != null)
          myPlantsActionWriterProvider.overrideWithValue(writer),
      ],
    );
    container.listen(myPlantsViewProvider, (_, _) {});
  }

  final FakeFirebaseFirestore firestore;
  final FlushApi api = FlushApi();
  DateTime clock;
  late final ProviderContainer container;

  MyPlantsOutbox get outbox => container.read(myPlantsOutboxProvider);
  MyPlantsView get view => container.read(myPlantsViewProvider);

  CollectionReference<Map<String, dynamic>> get mirror =>
      firestore.collection('users').doc(uid).collection('my_plants');

  CollectionReference<Map<String, dynamic>> get actions =>
      firestore.collection('users').doc(uid).collection('my_plants_actions');

  Future<void> putPlant(Map<String, dynamic> doc) =>
      mirror.doc(doc['uuid'] as String).set(doc);
}

/// Lets streams, futures and listeners run.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}

/// The lifecycle events of the app going to the background.
void goToBackground(WidgetTester tester) {
  for (final s in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(s);
  }
}
