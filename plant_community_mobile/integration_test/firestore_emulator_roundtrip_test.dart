import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_repository.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';

/// Emulator-backed offline→online round-trip for the Firestore sync layer.
///
/// The fake-based suites (`test/features/my_plants/`) verify the UI contract
/// — a queued My Plants change is laid over the list at once — but
/// `FakeFirebaseFirestore` has no network, so they cannot exercise the literal
/// SDK write-queue flush of an outbox doc across a reconnect. This test closes that gap against a
/// real `FirebaseFirestore` pointed at the Firebase emulator suite.
///
/// ## How it is gated
///
/// Connection details arrive via `--dart-define` (compile-time), NOT a runtime
/// env var: an integration test executes ON the device/simulator, where the host
/// shell's environment is not visible. When `FIRESTORE_EMULATOR_HOST` is unset
/// the test is skipped, so:
///   * plain `flutter test` (which only scans `test/`) never sees this file, and
///   * a device run without the define is a clean skip, not a failure.
///
/// ## How to run it
///
/// ```bash
/// # from the repo root (firebase.json with the emulators block lives there)
/// ./plant_community_mobile/scripts/run_firestore_emulator_test.sh <device-id>
/// ```
///
/// or manually (no FIREBASE_* config defines needed — the native [DEFAULT] app
/// supplies them; the emulator --project just matches that native projectId):
///
/// ```bash
/// firebase emulators:exec --project plant-community-prod --only auth,firestore \
///   "cd plant_community_mobile && flutter test \
///      integration_test/firestore_emulator_roundtrip_test.dart -d <device-id> \
///      --dart-define=FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 \
///      --dart-define=FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099"
/// ```
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const firestoreHostPort = String.fromEnvironment('FIRESTORE_EMULATOR_HOST');
  const authHostPort = String.fromEnvironment('FIREBASE_AUTH_EMULATOR_HOST');

  group('Firestore offline→online round-trip (emulator)', () {
    testWidgets(
      'a write queued offline flushes to the emulator server on reconnect',
      (tester) async {
        // Single budget for every async step, tunable in one place (e.g. bump
        // for a slow CI runner).
        const stepTimeout = Duration(seconds: 15);

        final (fsHost, fsPort) = _splitHostPort(firestoreHostPort);
        // Auth shares the emulator host; default to the conventional 9099 port
        // when only the Firestore define is supplied.
        final (authHost, authPort) = _splitHostPort(
          authHostPort.isNotEmpty ? authHostPort : '$fsHost:9099',
        );

        // --- Wire Firebase up against the local emulators ---
        // iOS/Android auto-configure the native [DEFAULT] app from the bundled
        // GoogleService-Info.plist / google-services.json. initializeApp() with
        // NO options adopts that native config; passing options would throw
        // [core/duplicate-app]. (Firebase.apps is empty Dart-side until this
        // first call, even when the native app already exists.)
        if (Firebase.apps.isEmpty) {
          await Firebase.initializeApp();
        }

        await FirebaseAuth.instance.useAuthEmulator(authHost, authPort);

        // The Firestore rules enforce `request.auth.uid == userId` server-side,
        // so the queued write would be rejected on flush unless we are signed in
        // as the document owner. Sign in first and use the emulator-issued uid.
        final cred = await FirebaseAuth.instance.signInAnonymously();
        final uid = cred.user!.uid;

        // Reading firebaseFirestoreProvider applies the app's persistence
        // `settings` (no host). It must run BEFORE useFirestoreEmulator:
        // settings applied after it would clobber the emulator host and send
        // traffic to prod.
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final db = container.read(firebaseFirestoreProvider);

        FirebaseFirestore.instance.useFirestoreEmulator(fsHost, fsPort);

        addTearDown(() async {
          await FirebaseAuth.instance.signOut();
        });

        // The phone's only write path: one My Plants outbox doc. The flush
        // API is unreachable here and its failure is swallowed by design.
        final outbox = MyPlantsOutbox(
          db: db,
          api: ApiService(baseUrl: 'http://127.0.0.1:1/api/v1'),
          uid: uid,
        );
        final repo = MyPlantsRepository(db);
        const plant = '0b6f2a3e-1c4d-4e5f-8a9b-0c1d2e3f4a51';

        // --- Offline: queue a write, assert it is locally readable + pending ---
        await FirebaseFirestore.instance.disableNetwork();
        await outbox.logCare(plant, CareType.watering);

        bool isOurs(ActionDoc a) =>
            a.type == 'log_care' && a.payload['plant'] == plant;
        final cached = await repo
            .watchActionsSnapshot(uid)
            .firstWhere((s) => s.actions.any(isOurs))
            .timeout(stepTimeout);
        final queued = cached.actions.firstWhere(isOurs);
        expect(
          queued.pendingWrite,
          isTrue,
          reason: 'offline write should be pending server acknowledgement',
        );
        expect(
          cached.fromCache,
          isTrue,
          reason: 'reads while offline come from the local cache',
        );

        // --- Online: reconnect; the queued write flushes to the server ---
        await FirebaseFirestore.instance.enableNetwork();
        await db.waitForPendingWrites().timeout(stepTimeout);

        // --- Independent server read proves the doc reached the emulator ---
        final serverDoc = await FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .collection('my_plants_actions')
            .doc(queued.id)
            .get(const GetOptions(source: Source.server))
            .timeout(stepTimeout);
        expect(
          serverDoc.exists,
          isTrue,
          reason: 'document must be present on the emulator server',
        );
        expect(
          serverDoc.metadata.isFromCache,
          isFalse,
          reason: 'a Source.server read must not be served from cache',
        );
        expect(serverDoc.data()?['type'], 'log_care');
        expect(serverDoc.data()?['payload'], {
          'plant': plant,
          'activity': 'watering',
        });
      },
      // Emulator gate: skipped unless --dart-define=FIRESTORE_EMULATOR_HOST is
      // supplied (see the file header for the full run command). Keeps plain
      // `flutter test` and define-less device runs green.
      skip: firestoreHostPort.isEmpty,
      // Overall ceiling so an unreachable emulator fails the test instead of
      // hanging forever: the un-awaited-with-timeout calls (initializeApp,
      // useAuthEmulator, signInAnonymously, enable/disableNetwork) have no
      // per-step timeout of their own.
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

/// Splits a `host:port` string on the final colon, so bracketed IPv6 hosts
/// (e.g. `[::1]:8080`) keep their address intact.
(String, int) _splitHostPort(String value) {
  final idx = value.lastIndexOf(':');
  final port = idx < 0 ? null : int.tryParse(value.substring(idx + 1));
  if (idx < 0 || port == null) {
    throw ArgumentError.value(value, 'value', 'expected "host:port"');
  }
  return (value.substring(0, idx), port);
}
