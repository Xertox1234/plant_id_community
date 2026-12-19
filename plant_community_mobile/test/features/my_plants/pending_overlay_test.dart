import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_repository.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_overlay.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';

MyPlant _plant(
  String uuid, {
  String name = 'Plant',
  List<NextTask> tasks = const [],
}) => MyPlant(
  uuid: uuid,
  commonName: name,
  scientificName: '',
  health: const PlantHealth(
    status: 'healthy',
    label: 'Healthy',
    source: 'default',
    summary: '',
  ),
  nextTasks: tasks,
  addedAt: DateTime.utc(2026, 1, 1),
);

ActionDoc _action(
  String id,
  String type,
  Map<String, dynamic> payload,
  DateTime ts, {
  String? status,
  String? reason,
}) => ActionDoc(
  id: id,
  type: type,
  payload: payload,
  clientTs: ts,
  status: status,
  reason: reason,
  pendingWrite: false,
);

void main() {
  final t0 = DateTime.utc(2026, 12, 18, 10);

  test('overlay_applies_in_client_ts_order', () {
    final mirror = [_plant('p1'), _plant('p2', name: 'Old')];
    // Listed out of order: applyPending sorts by clientTs itself.
    final pending = [
      _action('a2', 'remove', {
        'plant': 'p1',
      }, t0.add(const Duration(minutes: 1))),
      _action('a1', 'set_health', {'plant': 'p1', 'status': 'fair'}, t0),
      _action('e2', 'edit', {
        'plant': 'p2',
        'common_name': 'Second',
      }, t0.add(const Duration(minutes: 5))),
      _action('e1', 'edit', {
        'plant': 'p2',
        'common_name': 'First',
        'notes': 'by the window',
      }, t0.add(const Duration(minutes: 2))),
    ];
    final shown = applyPending(mirror, pending);
    expect(shown.map((p) => p.uuid), ['p2']);
    expect(shown.single.commonName, 'Second');
    expect(shown.single.notes, 'by the window');
  });

  test('set_health sets status, label and manual source', () {
    final shown = applyPending(
      [_plant('p1')],
      [
        _action('a', 'set_health', {'plant': 'p1', 'status': 'struggling'}, t0),
      ],
    );
    expect(shown.single.health.status, 'struggling');
    expect(shown.single.health.label, 'Struggling');
    expect(shown.single.health.source, 'manual');
  });

  test('set_schedule sets the intervals; 0 ends feeding', () {
    final due = DateTime.utc(2026, 12, 20);
    final shown = applyPending(
      [
        _plant(
          'p1',
          tasks: [
            NextTask(type: CareType.watering, due: due),
            NextTask(type: CareType.fertilizing, due: due),
          ],
        ),
      ],
      [
        _action('a', 'set_schedule', {
          'plant': 'p1',
          'watering_days': 5,
          'fertilizing_days': 0,
          'reminders_enabled': false,
        }, t0),
      ],
    );
    final care = shown.single.care;
    expect(care.wateringDays, 5);
    expect(care.fertilizingDays, isNull);
    expect(care.remindersEnabled, isFalse);
    expect(care.editedByOwner, isTrue);
    expect(shown.single.nextTasks.map((t) => t.type), [CareType.watering]);
  });

  test('overlay_log_care_marks_awaiting_without_new_date', () {
    final due = DateTime.utc(2026, 12, 17, 9);
    final shown = applyPending(
      [
        _plant(
          'p1',
          tasks: [
            NextTask(type: CareType.watering, due: due),
            NextTask(type: CareType.fertilizing, due: due),
          ],
        ),
      ],
      [
        _action('a', 'log_care', {'plant': 'p1', 'activity': 'watering'}, t0),
      ],
    );
    final tasks = shown.single.nextTasks;
    final water = tasks.firstWhere((t) => t.type == CareType.watering);
    final feed = tasks.firstWhere((t) => t.type == CareType.fertilizing);
    expect(water.awaitingServer, isTrue);
    expect(water.due, due, reason: 'the phone never guesses the next date');
    expect(feed.awaitingServer, isFalse);
    expect(shown.single.recentCare.first.activity, 'watering');
    expect(shown.single.recentCare.first.at, t0);
  });

  test('overlay_ignores_processed_actions', () {
    final shown = applyPending(
      [_plant('p1'), _plant('p2')],
      [
        _action('a', 'remove', {'plant': 'p1'}, t0, status: 'applied'),
        _action(
          'b',
          'remove',
          {'plant': 'p2'},
          t0,
          status: 'rejected',
          reason: 'plant_gone',
        ),
      ],
    );
    expect(shown.map((p) => p.uuid), ['p1', 'p2']);
  });

  test('keep_scan changes no plant and an unknown plant is ignored', () {
    final mirror = [_plant('p1')];
    final shown = applyPending(mirror, [
      _action('k', 'keep_scan', {'scan': 's1'}, t0),
      _action('x', 'remove', {'plant': 'nope'}, t0),
    ]);
    expect(shown.map((p) => p.uuid), ['p1']);
    expect(shown.single.commonName, 'Plant');
  });

  test('pendingKeptScans lists only unprocessed keep_scan actions', () {
    final kept = pendingKeptScans([
      _action('k1', 'keep_scan', {'scan': 's1'}, t0),
      _action('k2', 'keep_scan', {'scan': 's2'}, t0, status: 'applied'),
      _action('r', 'remove', {'plant': 'p1'}, t0),
    ]);
    expect(kept, {'s1'});
  });

  group('dueCare', () {
    final now = DateTime(2026, 12, 18, 15); // local
    test('today and earlier, latest-late first, awaiting excluded', () {
      final plants = [
        _plant(
          'today',
          tasks: [
            NextTask(
              type: CareType.watering,
              due: DateTime(2026, 12, 18, 23).toUtc(),
            ),
          ],
        ),
        _plant(
          'late3',
          tasks: [
            NextTask(
              type: CareType.fertilizing,
              due: DateTime(2026, 12, 15, 8).toUtc(),
            ),
          ],
        ),
        _plant(
          'future',
          tasks: [
            NextTask(
              type: CareType.watering,
              due: DateTime(2026, 12, 19, 0, 1).toUtc(),
            ),
          ],
        ),
        _plant(
          'awaiting',
          tasks: [
            NextTask(
              type: CareType.watering,
              due: DateTime(2026, 12, 10).toUtc(),
              awaitingServer: true,
            ),
          ],
        ),
      ];
      final due = dueCareFor(plants, now);
      expect(due.map((d) => d.plant.uuid), ['late3', 'today']);
      expect(due.map((d) => d.lateDays), [3, 0]);
      expect(due.first.task.type, CareType.fertilizing);
    });
  });
}
