import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_mirror.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/my_plants/my_plants_constants.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/my_plants_test_support.dart';

const _water = LogCare(plant: monsteraId, activity: 'watering');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('outbox payload omits unset keys', () {
    expect(const SetSchedule(plant: 'p', wateringDays: 9).payload(), {
      'plant': 'p',
      'watering_days': 9,
    });
    expect(
      const SetSchedule(
        plant: 'p',
        fertilizingDays: 0,
        remindersEnabled: false,
      ).payload(),
      {'plant': 'p', 'fertilizing_days': 0, 'reminders_enabled': false},
    );
    expect(const EditPlant(plant: 'p', commonName: 'Fern').payload(), {
      'plant': 'p',
      'common_name': 'Fern',
    });
    // Empty notes clear the notes, so they are sent.
    expect(const EditPlant(plant: 'p', notes: '').payload(), {
      'plant': 'p',
      'notes': '',
    });
    expect(const KeepScan(scan: 's').payload(), {'scan': 's'});
    expect(const KeepScan(scan: 's').type, 'keep_scan');
    expect(const RemovePlant(plant: 'p').type, 'remove');
    expect(const SetHealth(plant: 'p', status: 'thriving').payload(), {
      'plant': 'p',
      'status': 'thriving',
    });
  });

  testWidgets('outbox writes exact rule shape', (tester) async {
    final h = Harness();
    final id = h.outbox.send(_water);
    await settle(tester);

    expect(id, hasLength(36));
    final doc = await h.actions.doc(id).get();
    expect(doc.exists, isTrue);
    final data = doc.data()!;
    expect(data.keys.toSet(), {'type', 'payload', 'client_ts'});
    expect(data['type'], 'log_care');
    expect(data['payload'], {'plant': monsteraId, 'activity': 'watering'});
    expect(data['client_ts'], isA<Timestamp>());
    h.container.dispose();
  });

  testWidgets('undo within window writes nothing', (tester) async {
    final h = Harness();
    final id = h.outbox.send(_water, undoWindow: const Duration(seconds: 4));
    await settle(tester);
    expect(h.view.syncing, isTrue); // shown while held

    expect(h.outbox.undo(id), isTrue);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect((await h.actions.get()).docs, isEmpty);
    expect(h.outbox.undo(id), isFalse);
    expect(h.view.syncing, isFalse);
    expect(h.api.flushes, 0);
    h.container.dispose();
  });

  testWidgets('held action is written when its window ends', (tester) async {
    final h = Harness();
    final id = h.outbox.send(_water, undoWindow: const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 3));
    expect((await h.actions.doc(id).get()).exists, isFalse);
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect((await h.actions.doc(id).get()).exists, isTrue);
    expect(h.outbox.undo(id), isFalse);
    h.container.dispose();
  });

  testWidgets('test_pending_commit_flushed_on_pause', (tester) async {
    final h = Harness();
    final id = h.outbox.send(_water, undoWindow: const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 1));
    expect((await h.actions.doc(id).get()).exists, isFalse);

    goToBackground(tester);
    await settle(tester);
    expect((await h.actions.doc(id).get()).exists, isTrue);
    expect(h.outbox.undo(id), isFalse);
    h.container.dispose();
  });

  for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
    testWidgets('a held action is written on ${state.name} alone', (
      tester,
    ) async {
      final h = Harness();
      final id = h.outbox.send(_water, undoWindow: const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 1));
      expect((await h.actions.doc(id).get()).exists, isFalse);

      // iOS can suspend the app here, before any `paused`.
      tester.binding.handleAppLifecycleStateChanged(state);
      await settle(tester);
      expect((await h.actions.doc(id).get()).exists, isTrue);
      expect(h.outbox.undo(id), isFalse);
      h.container.dispose();
    });
  }

  testWidgets('a flush runs on resume', (tester) async {
    final h = Harness();
    goToBackground(tester);
    await settle(tester);
    expect(h.api.flushes, 0);

    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    expect(h.api.flushes, 1);
    h.container.dispose();
  });

  testWidgets('a 503 flush is swallowed and the next one still runs', (
    tester,
  ) async {
    final h = Harness();
    h.api.busy = true;
    final done = h.outbox.flush();
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    await expectLater(done, completes);
    expect(h.api.flushes, 1);

    h.api.busy = false;
    unawaited(h.outbox.flush());
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    expect(h.api.flushes, 2);
    h.container.dispose();
  });

  testWidgets('a flush runs when the mirror goes from cached to live', (
    tester,
  ) async {
    final mirror = StreamController<MirrorSnapshot>();
    final api = FlushApi();
    final container = ProviderContainer(
      overrides: [
        firebaseFirestoreProvider.overrideWithValue(FakeFirebaseFirestore()),
        currentUserIdProvider.overrideWithValue(uid),
        apiServiceProvider.overrideWithValue(api),
        myPlantsMirrorProvider(uid).overrideWith((ref) => mirror.stream),
      ],
    );
    container.listen(myPlantsViewProvider, (_, _) {});
    container.read(myPlantsOutboxProvider);

    mirror.add(const MirrorSnapshot(plants: [], isFromCache: true));
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    mirror.add(const MirrorSnapshot(plants: [], isFromCache: true));
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    expect(api.flushes, 0);

    mirror.add(const MirrorSnapshot(plants: [], isFromCache: false));
    await settle(tester);
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    expect(api.flushes, 1);

    // Live to live is not a reconnect.
    mirror.add(const MirrorSnapshot(plants: [], isFromCache: false));
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    expect(api.flushes, 1);
    container.dispose();
    unawaited(mirror.close());
  });

  testWidgets('flush runs after the write ack', (tester) async {
    final ack = Completer<void>();
    final written = <String>[];
    final h = Harness(
      writer: (uid, id, data) {
        written.add(id);
        return ack.future;
      },
    );
    h.outbox.send(_water);
    await tester.pump(const Duration(seconds: 5));
    expect(written, hasLength(1));
    expect(h.api.flushes, 0);

    ack.complete();
    await settle(tester);
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    expect(h.api.requests.map((r) => '${r.$1} ${r.$2}'), [
      'POST /calendar/api/my-plants/actions/flush/',
    ]);
    h.container.dispose();
  });

  testWidgets('flush coalesces and swallows connectivity', (tester) async {
    final h = Harness();
    h.outbox.send(_water);
    await tester.pump(const Duration(milliseconds: 500));
    h.outbox.send(const LogCare(plant: pothosId, activity: 'watering'));
    await tester.pump(const Duration(milliseconds: 500));
    h.outbox.send(const SetHealth(plant: monsteraId, status: 'healthy'));
    await settle(tester);
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    expect(h.api.flushes, 1);

    h.api.offline = true;
    final done = h.outbox.flush();
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    await expectLater(done, completes);
    expect(h.api.flushes, 2);
    h.container.dispose();
  });

  testWidgets('a flush asked during a POST runs once more after it', (
    tester,
  ) async {
    final h = Harness();
    final first = h.outbox.flush();
    await tester.pump(myPlantsFlushCoalesce);
    // The POST is in flight (RecordingApiService answers on a microtask).
    unawaited(h.outbox.flush());
    await settle(tester);
    await first;
    await tester.pump(myPlantsFlushCoalesce);
    await settle(tester);
    expect(h.api.flushes, 2);
    h.container.dispose();
  });

  testWidgets('rules-refused write drops overlay with notice', (tester) async {
    final h = Harness(
      writer: (uid, id, data) => Future<void>.error(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      ),
    );
    await h.putPlant(mirrorDoc());
    await settle(tester);

    final id = h.outbox.send(_water);
    await settle(tester);
    await tester.pump(const Duration(seconds: 3));

    final view = h.view;
    expect(view.syncing, isFalse);
    expect(view.plants.single.recentCare, hasLength(1)); // mirror's only
    final notice = view.rejections.single;
    expect(notice.actionId, id);
    expect(notice.type, 'log_care');
    expect(notice.message, "That change couldn't be saved.");
    expect(h.api.flushes, 0);

    h.outbox.dismissRejection(id);
    expect(h.view.rejections, isEmpty);
    h.container.dispose();
  });

  testWidgets('a refusal after the doc vanished retracts the applied overlay', (
    tester,
  ) async {
    final refuse = Completer<void>();
    late Harness h;
    h = Harness(
      writer: (uid, id, data) async {
        await h.actions.doc(id).set(data);
        return refuse.future;
      },
    );
    await h.putPlant(mirrorDoc());
    await settle(tester);

    final id = h.outbox.send(_water);
    await settle(tester);
    expect(h.view.plants.single.recentCare, hasLength(2));

    // The cache drops the refused doc before the set() error arrives.
    await h.actions.doc(id).delete();
    await settle(tester);
    expect(h.view.plants.single.recentCare, hasLength(2)); // applied gap

    refuse.completeError(
      FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
    );
    await settle(tester);
    expect(h.view.plants.single.recentCare, hasLength(1));
    expect(h.view.syncing, isFalse);
    expect(h.view.rejections.single.reason, writeRefusedReason);
    h.container.dispose();
  });
  group('account changes', () {
    late _Uid uidState;
    late FakeFirebaseFirestore firestore;
    late ProviderContainer container;

    setUp(() {
      firestore = FakeFirebaseFirestore();
      container = ProviderContainer(
        overrides: [
          firebaseFirestoreProvider.overrideWithValue(firestore),
          currentUserIdProvider.overrideWith((ref) => ref.watch(_uidProvider)),
          apiServiceProvider.overrideWithValue(FlushApi()),
          myPlantsClockProvider.overrideWithValue(
            () => DateTime.utc(2026, 12, 18, 16),
          ),
        ],
      );
      container.listen(myPlantsOutboxProvider, (_, _) {});
      uidState = container.read(_uidProvider.notifier);
    });

    tearDown(() => container.dispose());

    CollectionReference<Map<String, dynamic>> actionsOf(String u) =>
        firestore.collection('users').doc(u).collection('my_plants_actions');

    testWidgets('a direct switch to another account drops the held actions', (
      tester,
    ) async {
      uidState.set(uid);
      final outbox = container.read(myPlantsOutboxProvider);
      outbox.send(_water, undoWindow: const Duration(seconds: 4));

      uidState.set('someone-else');
      container.read(myPlantsOutboxProvider);
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);

      expect((await actionsOf(uid).get()).docs, isEmpty);
      expect((await actionsOf('someone-else').get()).docs, isEmpty);
    });

    testWidgets('commitHeld writes the held actions under their account', (
      tester,
    ) async {
      uidState.set(uid);
      final outbox = container.read(myPlantsOutboxProvider);
      final id = outbox.send(_water, undoWindow: const Duration(seconds: 4));

      await outbox.commitHeld();
      uidState.set(null);
      container.read(myPlantsOutboxProvider);
      await settle(tester);

      expect((await actionsOf(uid).doc(id).get()).exists, isTrue);
    });

    testWidgets('a send after sign-out does not throw and writes nothing', (
      tester,
    ) async {
      uidState.set(uid);
      // The plant screen holds its outbox and may send from dispose.
      final stale = container.read(myPlantsOutboxProvider);
      uidState.set(null);
      final current = container.read(myPlantsOutboxProvider);
      await settle(tester);

      expect(() => stale.send(_water), returnsNormally);
      expect(() => current.send(_water), returnsNormally);
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);

      expect((await actionsOf(uid).get()).docs, isEmpty);
    });
  });
}

class _Uid extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? value) => state = value;
}

final _uidProvider = NotifierProvider<_Uid, String?>(_Uid.new);
