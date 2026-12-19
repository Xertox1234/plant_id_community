import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';

import 'support/my_plants_test_support.dart';

void main() {
  group('fromMirror', () {
    test('fromMirror parses a real slice-2 doc', () {
      final p = MyPlant.fromMirror(monsteraId, mirrorDoc());

      expect(p.uuid, monsteraId);
      expect(p.commonName, 'Monstera');
      expect(p.scientificName, 'Monstera deliciosa');
      expect(p.photoUrl, startsWith('https://api.houseplant-md.com/'));
      expect(p.health.status, 'fair');
      expect(p.health.label, 'Needs attention');
      expect(p.health.source, 'scan');
      expect(p.health.summary, 'Leaf spot');
      expect(p.health.updatedAt, DateTime.utc(2026, 12, 11, 1, 4, 51));
      expect(p.nextTasks.map((t) => t.taskType), ['watering', 'fertilizing']);
      expect(p.nextTasks.first.scheduledDate, DateTime.utc(2026, 12, 21));
      // A slice-2 doc carries no task uuid: parsed, never claimed.
      expect(p.nextTasks.map((t) => t.uuid), [null, null]);
      expect(p.addedAt, DateTime.utc(2026, 11, 2, 16, 30, 12, 418, 230));
      expect(p.notes, 'By the east window.');
      expect(p.care.wateringDays, 7);
      expect(p.care.fertilizingDays, 30);
      expect(p.care.remindersEnabled, isTrue);
      expect(p.care.editedByOwner, isFalse);
      expect(p.care.suggested?.wateringDays, 7);
      expect(p.conditions?.light, 'Bright indirect');
      expect(p.conditions?.humidityMax, 70);
      expect(p.recentCare.single.activityType, 'watering');
      expect(p.healthHistory, hasLength(2));
      expect(p.healthHistory.first.scanUuid, isNotNull);
      expect(p.healthHistory.last.scanUuid, isNull);
      expect(p.healthHistory.last.source, 'manual');
      expect(p.healthHistory.first.label, 'Needs attention');
      // Mirrored before entries carried a label: the status, in words.
      expect(p.healthHistory.last.label, 'Healthy');
      expect(p.pendingRescans, isEmpty);
      expect(p.mirroredAt, DateTime.utc(2026, 12, 18, 16));
    });

    test('a next task carries its uuid when the doc has one', () {
      final p = MyPlant.fromMirror(
        monsteraId,
        mirrorDoc(
          nextTasks: [
            {
              'uuid': '9b2f8c1e-3d4a-4b5c-8d6e-7f8a9b0c1d2e',
              'task_type': 'watering',
              'scheduled_date': '2026-12-20T17:00:00.123456-07:00',
            },
          ],
        ),
      );

      final task = p.nextTasks.single;
      expect(task.uuid, '9b2f8c1e-3d4a-4b5c-8d6e-7f8a9b0c1d2e');
      expect(task.scheduledDate, DateTime.utc(2026, 12, 21, 0, 0, 0, 123, 456));
    });

    test('null conditions, empty lists and a relative photo_url', () {
      final p = MyPlant.fromMirror(
        pothosId,
        mirrorDoc(
          uuid: pothosId,
          photoUrl: '/media/plants/pothos.jpg',
          withConditions: false,
          nextTasks: [],
          recentCare: [],
          fertilizingDays: null,
          pendingRescans: [
            {
              'scan_uuid': '1c2d3e4f-5a6b-4c7d-8e9f-0a1b2c3d4e5f',
              'created_at': '2026-12-17T20:00:00-07:00',
            },
          ],
        ),
      );
      expect(p.photoUrl, '/media/plants/pothos.jpg');
      expect(p.conditions, isNull);
      expect(p.nextTasks, isEmpty);
      expect(p.recentCare, isEmpty);
      expect(p.care.fertilizingDays, isNull);
      expect(p.pendingRescans.single.createdAt, DateTime.utc(2026, 12, 18, 3));
    });

    test('a schema other than 1 and missing optional keys still parse', () {
      final doc = mirrorDoc(schema: 2)
        ..remove('conditions')
        ..remove('health_history')
        ..remove('pending_rescans')
        ..remove('notes')
        ..remove('photo_url');
      final p = MyPlant.fromMirror(monsteraId, doc);
      expect(p.commonName, 'Monstera');
      expect(p.conditions, isNull);
      expect(p.healthHistory, isEmpty);
      expect(p.notes, '');
      expect(p.photoUrl, isNull);
    });
  });

  group('day maths', () {
    // Local DateTimes: the label follows the phone's calendar date, whatever
    // its offset (run with TZ=America/Edmonton to see it non-UTC).
    test('dueLabel across midnight', () {
      final due = DateTime(2026, 12, 18, 23, 30);
      expect(dueLabel(due, DateTime(2026, 12, 18, 8)), 'Today');
      expect(dueLabel(due, DateTime(2026, 12, 18, 23, 59)), 'Today');
      expect(dueLabel(due, DateTime(2026, 12, 19, 0, 5)), '1 day late');
      expect(dueLabel(due, DateTime(2026, 12, 21, 0, 5)), '3 days late');
      expect(dueLabel(due, DateTime(2026, 12, 17, 23, 59)), 'Tomorrow');
      expect(
        dueLabel(DateTime(2026, 12, 21, 0, 1), DateTime(2026, 12, 18, 23, 30)),
        'In 3 days',
      );
      // The same instant given in UTC reads by its local date.
      expect(dueLabel(due.toUtc(), DateTime(2026, 12, 18, 8)), 'Today');
      expect(daysUntil(due.toUtc(), DateTime(2026, 12, 19, 0, 5)), -1);
    });

    test('daysUntil counts calendar days across a DST change', () {
      // Spring forward in North America: 2027-03-14 has 23 hours.
      expect(
        daysUntil(DateTime(2027, 3, 15, 0, 30), DateTime(2027, 3, 13, 23, 30)),
        2,
      );
    });

    test('nextAfterLog late and early', () {
      final due = DateTime.utc(2026, 12, 15, 17);
      // Late: counted from the log.
      expect(
        nextAfterLog(due, DateTime.utc(2026, 12, 18, 9), 7),
        DateTime.utc(2026, 12, 25, 9),
      );
      // Early: counted from the due date, never pulled earlier.
      expect(
        nextAfterLog(due, DateTime.utc(2026, 12, 13, 9), 7),
        DateTime.utc(2026, 12, 22, 17),
      );
    });
  });

  test('resolvePlantPhotoUrl keeps absolute URLs and resolves bare paths', () {
    const base = 'http://10.0.2.2:8000/api/v1';
    expect(
      resolvePlantPhotoUrl('https://cdn.test/a.jpg', base),
      'https://cdn.test/a.jpg',
    );
    expect(
      resolvePlantPhotoUrl(
        '/api/v1/plant-identification/scans/x/photos/whole/',
        base,
      ),
      'http://10.0.2.2:8000/api/v1/plant-identification/scans/x/photos/whole/',
    );
    expect(resolvePlantPhotoUrl(null, base), isNull);
    expect(resolvePlantPhotoUrl('', base), isNull);
    expect(resolvePlantPhotoUrl('relative.jpg', base), isNull);
  });

  test('a history entry without a label reads its status in words', () {
    final doc = mirrorDoc()
      ..['health_history'] = [
        {
          'scan_uuid': null,
          'finished_at': '2026-11-20T10:00:00-07:00',
          'status': 'pest_damage',
          'summary': '',
          'source': 'scan',
        },
      ];
    final p = MyPlant.fromMirror(monsteraId, doc);
    expect(p.healthHistory.single.label, 'Pest damage');
  });
}
