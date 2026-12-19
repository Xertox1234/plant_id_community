import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';

/// Shaped like backend `mirror_document(plant)` output (slice 2).
Map<String, dynamic> fullDoc() => {
  'uuid': '11111111-1111-1111-1111-111111111111',
  'common_name': 'Monty',
  'scientific_name': 'Monstera deliciosa',
  'photo_url': 'https://api.example.com/media/monty.jpg',
  'health': {
    'status': 'fair',
    'label': 'Needs attention',
    'source': 'scan',
    'summary': 'Leaf spot',
    'updated_at': '2026-12-10T08:30:00Z',
  },
  'next_tasks': [
    {'task_type': 'watering', 'scheduled_date': '2026-12-20T00:00:00Z'},
    {'task_type': 'fertilizing', 'scheduled_date': '2026-12-25'},
  ],
  'added_at': '2026-12-01T12:00:00.123456Z',
  'notes': 'By the window',
  'care': {
    'watering_days': 7,
    'fertilizing_days': 30,
    'reminders_enabled': false,
    'edited_by_owner': true,
    'suggested': {'watering_days': 8, 'fertilizing_days': null},
  },
  'conditions': {
    'light': 'bright indirect',
    'temp_min_c': 15,
    'temp_max_c': 30,
    'humidity_min': 40,
    'humidity_max': 70,
  },
  'recent_care': [
    {
      'uuid': 'c1',
      'activity_type': 'watering',
      'notes': 'Soaked',
      'log_date': '2026-12-15T09:00:00Z',
    },
  ],
  'health_history': [
    {
      'scan_uuid': 's1',
      'finished_at': '2026-12-10T08:30:00Z',
      'status': 'fair',
      'summary': 'Leaf spot',
      'source': 'scan',
    },
    {
      'scan_uuid': null,
      'finished_at': '2026-12-02T08:30:00Z',
      'status': 'healthy',
      'summary': '',
      'source': 'manual',
    },
  ],
  'pending_rescans': [
    {'scan_uuid': 's2', 'created_at': '2026-12-11T10:00:00Z'},
  ],
  'schema': 1,
  'mirrored_at': '2026-12-18T00:00:00+00:00',
};

void main() {
  test('fromMirror_full_doc', () {
    final p = MyPlant.fromMirror(fullDoc());
    expect(p.uuid, '11111111-1111-1111-1111-111111111111');
    expect(p.commonName, 'Monty');
    expect(p.scientificName, 'Monstera deliciosa');
    expect(p.photoUrl, 'https://api.example.com/media/monty.jpg');
    expect(p.health.status, 'fair');
    expect(p.health.label, 'Needs attention');
    expect(p.health.source, 'scan');
    expect(p.health.summary, 'Leaf spot');
    expect(p.health.updatedAt, DateTime.utc(2026, 12, 10, 8, 30));
    expect(p.nextTasks.length, 2);
    expect(p.nextTasks[0].type, CareType.watering);
    expect(p.nextTasks[0].due, DateTime.utc(2026, 12, 20));
    expect(p.nextTasks[0].awaitingServer, isFalse);
    expect(p.nextTasks[1].type, CareType.fertilizing);
    expect(p.nextTasks[1].due, DateTime.utc(2026, 12, 25));
    expect(p.addedAt.isUtc, isTrue);
    expect(p.addedAt.year, 2026);
    expect(p.notes, 'By the window');
    expect(p.care.wateringDays, 7);
    expect(p.care.fertilizingDays, 30);
    expect(p.care.remindersEnabled, isFalse);
    expect(p.care.editedByOwner, isTrue);
    expect(p.care.suggestedWatering, 8);
    expect(p.care.suggestedFertilizing, isNull);
    expect(p.conditions!.light, 'bright indirect');
    expect(p.conditions!.tempMinC, 15);
    expect(p.conditions!.tempMaxC, 30);
    expect(p.conditions!.humidityMin, 40);
    expect(p.conditions!.humidityMax, 70);
    expect(p.recentCare.single.uuid, 'c1');
    expect(p.recentCare.single.activity, 'watering');
    expect(p.recentCare.single.notes, 'Soaked');
    expect(p.recentCare.single.at, DateTime.utc(2026, 12, 15, 9));
    expect(p.healthHistory.length, 2);
    expect(p.healthHistory[0].scanUuid, 's1');
    expect(p.healthHistory[1].scanUuid, isNull);
    expect(p.healthHistory[1].source, 'manual');
    expect(p.pendingRescans.single.scanUuid, 's2');
    expect(p.pendingRescans.single.createdAt, DateTime.utc(2026, 12, 11, 10));
  });

  test('fromMirror_missing_care_and_null_photo', () {
    final p = MyPlant.fromMirror({
      'uuid': 'u',
      'photo_url': null,
      'care': null,
    });
    expect(p.uuid, 'u');
    expect(p.photoUrl, isNull);
    expect(p.commonName, '');
    expect(p.notes, '');
    expect(p.care.wateringDays, isNull);
    expect(p.care.remindersEnabled, isTrue);
    expect(p.care.editedByOwner, isFalse);
    expect(p.care.suggestedWatering, isNull);
    expect(p.conditions, isNull);
    expect(p.nextTasks, isEmpty);
    expect(p.recentCare, isEmpty);
    expect(p.healthHistory, isEmpty);
    expect(p.pendingRescans, isEmpty);
    expect(p.health.status, 'healthy');
    expect(p.health.updatedAt, isNull);
    expect(MyPlant.fromMirror(<String, dynamic>{}).uuid, '');
  });

  test('fromMirror_unknown_task_type_skipped', () {
    final doc = fullDoc();
    doc['next_tasks'] = [
      {'task_type': 'pruning', 'scheduled_date': '2026-12-20T00:00:00Z'},
      {'task_type': 'watering', 'scheduled_date': '2026-12-21T00:00:00Z'},
      {'task_type': 'watering', 'scheduled_date': 'garbage'},
    ];
    final p = MyPlant.fromMirror(doc);
    expect(p.nextTasks.length, 1);
    expect(p.nextTasks.single.type, CareType.watering);
  });

  test('fromMirror_newer_schema_still_parses', () {
    final doc = fullDoc()
      ..['schema'] = 99
      ..['brand_new_field'] = {'x': 1};
    final p = MyPlant.fromMirror(doc);
    expect(p.commonName, 'Monty');
    expect(p.care.wateringDays, 7);
  });

  test('copyWith keeps untouched fields and sets awaitingServer', () {
    final p = MyPlant.fromMirror(fullDoc());
    final t = p.nextTasks.first.copyWith(awaitingServer: true);
    expect(t.awaitingServer, isTrue);
    expect(t.due, p.nextTasks.first.due);
    final q = p.copyWith(
      notes: 'new',
      health: p.health.copyWith(status: 'dead'),
    );
    expect(q.notes, 'new');
    expect(q.health.status, 'dead');
    expect(q.health.label, p.health.label);
    expect(q.commonName, p.commonName);
    expect(p.care.copyWith(remindersEnabled: true).remindersEnabled, isTrue);
  });

  test('fromMirror_parses_mirrored_at_and_copyWith_keeps_it', () {
    final p = MyPlant.fromMirror({
      'uuid': 'p1',
      'mirrored_at': '2026-12-18T10:00:00+00:00',
    });
    expect(p.mirroredAt, DateTime.utc(2026, 12, 18, 10));
    expect(p.copyWith(notes: 'x').mirroredAt, p.mirroredAt);
    expect(MyPlant.fromMirror({'uuid': 'p2'}).mirroredAt, isNull);
  });
}
