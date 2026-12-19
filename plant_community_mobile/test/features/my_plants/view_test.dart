import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/my_plants_test_support.dart';

String _iso(DateTime local) => local.toUtc().toIso8601String();

Map<String, dynamic> _task(String type, DateTime local) => {
  'task_type': type,
  'scheduled_date': _iso(local),
};

Map<String, dynamic> _log(String id, String type, DateTime local) => {
  'uuid': id,
  'activity_type': type,
  'notes': '',
  'log_date': _iso(local),
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('view groups due today, upcoming, done', (tester) async {
    final now = DateTime(2026, 12, 18, 12);
    final h = Harness(now: now);
    // Added second, so listed second.
    await h.putPlant(
      mirrorDoc(
        addedAt: _iso(DateTime(2026, 12, 1)),
        nextTasks: [
          _task('watering', DateTime(2026, 12, 16, 9)), // 2 days late
          _task('fertilizing', DateTime(2026, 12, 21, 9)), // in 3 days
        ],
        recentCare: [
          _log('l1', 'watering', DateTime(2026, 12, 16, 8)),
          _log('l2', 'fertilizing', DateTime(2026, 12, 1, 8)), // too old
        ],
      ),
    );
    await h.putPlant(
      mirrorDoc(
        uuid: pothosId,
        commonName: 'Pothos',
        addedAt: _iso(DateTime(2026, 11, 1)),
        nextTasks: [
          _task('watering', DateTime(2026, 12, 18, 23, 30)), // today
          _task('fertilizing', DateTime(2027, 1, 20, 9)), // beyond 14 days
          _task('repotting', DateTime(2026, 12, 10, 9)), // not care
        ],
        recentCare: [
          // A hand-set health is logged as an observation: not done care.
          _log('l4', 'health:healthy', DateTime(2026, 12, 17, 19)),
          _log('l3', 'watering', DateTime(2026, 12, 17, 18)),
        ],
      ),
    );
    await settle(tester);

    final view = h.view;
    expect(view.loaded, isTrue);
    expect(view.plants.map((p) => p.commonName), ['Pothos', 'Monstera']);
    expect(
      view.dueToday.map((d) => '${d.plant.commonName}:${d.task.taskType}'),
      ['Monstera:watering', 'Pothos:watering'],
    );
    expect(
      view.upcoming.map((d) => '${d.plant.commonName}:${d.task.taskType}'),
      ['Monstera:fertilizing'],
    );
    expect(view.doneRecently.map((d) => d.entry.uuid), ['l3', 'l1']);
    expect(view.syncing, isFalse);
    expect(view.plantById(pothosId)!.commonName, 'Pothos');
    expect(view.plantById('nope'), isNull);

    // Watering Pothos moves it out of today at once.
    h.outbox.send(
      const LogCare(plant: pothosId, activity: 'watering'),
      undoWindow: const Duration(seconds: 4),
    );
    await settle(tester);
    expect(h.view.dueToday.map((d) => d.plant.commonName), ['Monstera']);
    expect(h.view.syncing, isTrue);
    expect(h.view.doneRecently.first.plant.commonName, 'Pothos');
    h.container.dispose();
  });
}
