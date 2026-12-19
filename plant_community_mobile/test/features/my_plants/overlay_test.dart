import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/features/my_plants/my_plants_constants.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/my_plants_test_support.dart';

final _now = DateTime.utc(2026, 12, 18, 17);

PendingOverlay _p(String id, PlantAction a, {DateTime? at}) =>
    PendingOverlay(id: id, action: a, clientTs: at ?? _now);

MyPlant _plant([Map<String, dynamic>? doc]) {
  final d = doc ?? mirrorDoc();
  return MyPlant.fromMirror(d['uuid'] as String, d);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('overlay (pure)', () {
    test('overlay log_care moves next watering', () {
      final plant = _plant(
        mirrorDoc(
          nextTasks: [
            {
              'task_type': 'watering',
              'scheduled_date': '2026-12-17T17:00:00+00:00',
            },
            {
              'task_type': 'fertilizing',
              'scheduled_date': '2027-01-05T17:00:00+00:00',
            },
          ],
        ),
      );
      final out = overlay(
        [plant],
        [_p('a1', const LogCare(plant: monsteraId, activity: 'watering'))],
        _now,
      ).single;

      expect(out.recentCare.first.activityType, 'watering');
      expect(out.recentCare.first.logDate, _now);
      expect(out.recentCare, hasLength(2));
      // 1 day late, logged now: the next is now + 7 days.
      expect(
        out.nextTaskOf('watering')!.scheduledDate,
        DateTime.utc(2026, 12, 25, 17),
      );
      expect(
        out.nextTaskOf('fertilizing')!.scheduledDate,
        DateTime.utc(2027, 1, 5, 17),
      );
    });

    test('overlay remove hides plant', () {
      final out = overlay(
        [_plant(), _plant(mirrorDoc(uuid: pothosId, commonName: 'Pothos'))],
        [_p('a1', const RemovePlant(plant: monsteraId))],
        _now,
      );
      expect(out.map((p) => p.commonName), ['Pothos']);
    });

    test('set_schedule, set_health, edit and keep_scan', () {
      final plant = _plant(
        mirrorDoc(
          pendingRescans: [
            {'scan_uuid': 'scan-1', 'created_at': '2026-12-17T20:00:00Z'},
          ],
        ),
      );
      final out = overlay(
        [plant],
        [
          _p(
            'a1',
            const SetSchedule(
              plant: monsteraId,
              wateringDays: 10,
              fertilizingDays: 0,
              remindersEnabled: false,
            ),
          ),
          _p('a2', const SetHealth(plant: monsteraId, status: 'thriving')),
          _p('a3', const EditPlant(plant: monsteraId, notes: '')),
          _p('a4', const KeepScan(scan: 'scan-1')),
        ],
        _now,
      ).single;

      expect(out.care.wateringDays, 10);
      expect(out.care.fertilizingDays, isNull);
      expect(out.care.remindersEnabled, isFalse);
      expect(out.care.editedByOwner, isTrue);
      // Last watering 2026-12-13 15:15 UTC + 10 days.
      expect(
        out.nextTaskOf('watering')!.scheduledDate,
        DateTime.utc(2026, 12, 23, 15, 15),
      );
      expect(out.nextTaskOf('fertilizing'), isNull);
      expect(out.health.status, 'thriving');
      expect(out.health.label, 'Thriving');
      expect(out.health.source, 'manual');
      expect(out.health.summary, '');
      expect(out.healthHistory.first.source, 'manual');
      expect(out.notes, '');
      expect(out.commonName, 'Monstera');
      expect(out.pendingRescans, isEmpty);
    });

    test('actions apply in (clientTs, id) order', () {
      final out = overlay(
        [_plant()],
        [
          _p(
            'b',
            const EditPlant(plant: monsteraId, commonName: 'Second'),
            at: _now,
          ),
          _p(
            'a',
            const EditPlant(plant: monsteraId, commonName: 'First'),
            at: _now,
          ),
          _p(
            'z',
            const EditPlant(plant: monsteraId, commonName: 'Earliest'),
            at: _now.subtract(const Duration(minutes: 1)),
          ),
        ],
        _now,
      ).single;
      expect(out.commonName, 'Second');
    });
  });

  group('applied gap', () {
    int waterings(MyPlantsView v) => v
        .plantById(monsteraId)!
        .recentCare
        .where((e) => e.activityType == 'watering')
        .length;

    testWidgets('settles on applied_actions, never on a clock', (tester) async {
      // The phone clock is a day ahead of the server.
      final h = Harness(now: DateTime.utc(2026, 12, 19, 16));
      await h.putPlant(mirrorDoc());
      await h.putPlant(mirrorDoc(uuid: pothosId, commonName: 'Pothos'));
      await settle(tester);

      final id = h.outbox.send(
        const EditPlant(plant: monsteraId, commonName: 'Swiss cheese'),
      );
      await settle(tester);
      expect(h.view.plantById(monsteraId)!.commonName, 'Swiss cheese');

      // The server applies it: the doc goes, the mirror is not rebuilt yet.
      await h.actions.doc(id).delete();
      await settle(tester);
      expect(h.view.plantById(monsteraId)!.commonName, 'Swiss cheese');
      expect(h.view.syncing, isTrue);

      // The rebuild lists it, dated earlier than the phone's clock.
      await h.putPlant(
        mirrorDoc(
          commonName: 'Swiss cheese',
          mirroredAt: '2026-12-18T16:00:03.000000+00:00',
          appliedActions: [id],
        ),
      );
      await settle(tester);
      expect(h.view.syncing, isFalse);
      expect(h.view.plantById(monsteraId)!.commonName, 'Swiss cheese');
      h.container.dispose();
    });

    testWidgets('mirror first: no duplicate', (tester) async {
      final h = Harness();
      await h.putPlant(mirrorDoc(recentCare: []));
      await settle(tester);
      final id = h.outbox.send(
        const LogCare(plant: monsteraId, activity: 'watering'),
      );
      await settle(tester);
      expect(waterings(h.view), 1);

      // The rebuild (with the log) lands while the outbox doc is still there.
      await h.putPlant(
        mirrorDoc(
          mirroredAt: '2026-12-18T16:00:05.000000+00:00',
          recentCare: [
            {
              'uuid': 'log-1',
              'activity_type': 'watering',
              'notes': '',
              'log_date': '2026-12-18T16:00:00+00:00',
            },
          ],
          appliedActions: [id],
        ),
      );
      await settle(tester);
      expect(waterings(h.view), 1);
      expect(h.view.syncing, isFalse);

      // Then the outbox doc goes: still one.
      await h.actions.doc(id).delete();
      await settle(tester);
      expect(waterings(h.view), 1);
      expect(h.view.syncing, isFalse);
      h.container.dispose();
    });

    testWidgets('stale rebuild: no flicker', (tester) async {
      final h = Harness();
      await h.putPlant(mirrorDoc());
      await settle(tester);
      final id = h.outbox.send(
        const EditPlant(plant: monsteraId, commonName: 'Swiss cheese'),
      );
      await settle(tester);
      await h.actions.doc(id).delete();
      await settle(tester);

      // A rebuild that read Postgres before the action applied: new
      // mirrored_at, old name, id not listed. The overlay stays.
      await h.putPlant(
        mirrorDoc(mirroredAt: '2026-12-18T16:00:02.000000+00:00'),
      );
      await settle(tester);
      expect(h.view.plantById(monsteraId)!.commonName, 'Swiss cheese');
      expect(h.view.syncing, isTrue);

      await h.putPlant(
        mirrorDoc(
          commonName: 'Swiss cheese',
          mirroredAt: '2026-12-18T16:00:04.000000+00:00',
          appliedActions: [id],
        ),
      );
      await settle(tester);
      expect(h.view.plantById(monsteraId)!.commonName, 'Swiss cheese');
      expect(h.view.syncing, isFalse);
      h.container.dispose();
    });

    test('a listed id is not overlaid even while still pending', () {
      final plant = _plant(mirrorDoc(appliedActions: ['a-1'], recentCare: []));
      final out = overlay(
        [plant],
        [_p('a-1', const LogCare(plant: monsteraId, activity: 'watering'))],
        _now,
      );
      expect(out.single.recentCare, isEmpty);
    });

    test("an applied overlay settles when its plant's doc is gone", () {
      final applied = _p(
        'a-1',
        const EditPlant(plant: monsteraId, commonName: 'X'),
      ).asApplied(_now);
      expect(applied.settled(const [], _now), isTrue);
      expect(applied.settled([_plant()], _now), isFalse);
      expect(
        applied.settled([_plant()], _now.add(myPlantsAppliedBackstop)),
        isTrue,
      );
    });

    testWidgets('a mirror that never rebuilds releases it after 2 minutes', (
      tester,
    ) async {
      final h = Harness();
      await h.putPlant(mirrorDoc());
      await settle(tester);
      final id = h.outbox.send(
        const EditPlant(plant: monsteraId, commonName: 'Swiss cheese'),
      );
      await settle(tester);
      await h.actions.doc(id).delete();
      await settle(tester);
      expect(h.view.syncing, isTrue);

      await tester.pump(myPlantsAppliedBackstop);
      await settle(tester);
      expect(h.view.syncing, isFalse);
      expect(h.view.plantById(monsteraId)!.commonName, 'Monstera');
      h.container.dispose();
    });
  });

  group('rejections', () {
    Future<void> rejectedDoc(Harness h, String id) => h.actions.doc(id).set({
      'type': 'keep_scan',
      'payload': {'scan': 'scan-1'},
      'client_ts': DateTime.utc(2026, 12, 18),
      'status': 'rejected',
      'reason': 'not_undecided',
    });

    testWidgets('rejected action drops overlay and yields one notice', (
      tester,
    ) async {
      final h = Harness();
      await h.putPlant(mirrorDoc());
      await settle(tester);
      final id = h.outbox.send(const RemovePlant(plant: monsteraId));
      await settle(tester);
      expect(h.view.plants, isEmpty);

      // The server rejects it (the plant was already removed on the web).
      await h.actions.doc(id).update({
        'status': 'rejected',
        'reason': 'plant_gone',
      });
      await settle(tester);
      expect(h.view.plants.single.uuid, monsteraId);
      expect(h.view.syncing, isFalse);
      final notice = h.view.rejections.single;
      expect(notice.actionId, id);
      expect(notice.type, 'remove');
      expect(
        notice.message,
        "That plant was removed, so the change wasn't saved.",
      );

      // Another emission of the same doc yields nothing new.
      await h.actions.doc(id).update({'reason': 'plant_gone'});
      await h.putPlant(mirrorDoc(mirroredAt: '2026-12-18T16:05:00+00:00'));
      await settle(tester);
      expect(h.view.rejections, hasLength(1));
      h.container.dispose();
    });

    testWidgets('an undismissed notice comes back after a restart', (
      tester,
    ) async {
      final first = Harness();
      await rejectedDoc(first, 'a-1');
      await settle(tester);
      expect(
        first.view.rejections.single.message,
        'That scan was already handled.',
      );
      first.container.dispose(); // killed before the owner saw it

      final second = Harness(firestore: first.firestore);
      await settle(tester);
      expect(second.view.rejections.single.actionId, 'a-1');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(seenRejectionsKey), isNull);
      second.container.dispose();
    });

    testWidgets('a dismissed notice never comes back', (tester) async {
      final first = Harness();
      await rejectedDoc(first, 'a-1');
      await settle(tester);
      first.outbox.dismissRejection('a-1');
      await settle(tester);
      expect(first.view.rejections, isEmpty);

      // The same doc again in this session: nothing.
      await first.actions.doc('a-1').update({'reason': 'not_undecided'});
      await settle(tester);
      expect(first.view.rejections, isEmpty);
      first.container.dispose();

      // A restart: same device storage, same outbox doc still there.
      final second = Harness(firestore: first.firestore);
      await settle(tester);
      expect(second.view.rejections, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(seenRejectionsKey), ['a-1']);
      second.container.dispose();
    });

    testWidgets('seen ids are capped at the newest 200', (tester) async {
      final seeded = [for (var i = 0; i < 201; i++) 's-$i'];
      SharedPreferences.setMockInitialValues({seenRejectionsKey: seeded});
      final h = Harness();
      await rejectedDoc(h, 'a-new');
      await settle(tester);
      expect(h.view.rejections.single.actionId, 'a-new');
      h.outbox.dismissRejection('a-new');
      await settle(tester);

      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getStringList(seenRejectionsKey)!;
      expect(stored, hasLength(seenRejectionsCap));
      expect(stored.first, 's-2');
      expect(stored.last, 'a-new');
      h.container.dispose();
    });

    test('rejection copy', () {
      expect(seenRejectionsCap, 200);
      expect(rejectionMessage('anything'), "A change couldn't be saved.");
      expect(
        rejectionMessage('invalid_payload'),
        "That change couldn't be saved.",
      );
    });
  });

  test('no signed-in user gives an empty view', () {
    final container = ProviderContainer(
      overrides: [currentUserIdProvider.overrideWithValue(null)],
    );
    addTearDown(container.dispose);
    expect(container.read(myPlantsViewProvider).plants, isEmpty);
  });
}
