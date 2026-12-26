// Push-tap routing (todo 311). These tests drive the FCM tap entry points
// at the transport layer — `FirebaseMessagingPlatform.onMessageOpenedApp`
// and a faked `FirebaseMessaging.getInitialMessage()` — NOT a physical-
// device notification-tray tap. A real on-device repro is blocked on todo
// 286 (Apple provisioning still missing for a distributed build); this is
// the closest coverage available until that lands.

import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firebase_messaging_platform_interface/firebase_messaging_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/auth/consent_sheet.dart';
import 'package:plant_community_mobile/features/auth/login_screen.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/providers/refresh_event.dart';
import 'package:plant_community_mobile/features/events/providers/shown_event.dart';
import 'package:plant_community_mobile/features/events/screens/event_form_screen.dart';
import 'package:plant_community_mobile/features/events/screens/event_screen.dart';
import 'package:plant_community_mobile/features/events/screens/events_screen.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_composer_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_thread_screen.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/services/forum_sync_store.dart';
import 'package:plant_community_mobile/features/forum/services/forum_unlock_store.dart';
import 'package:plant_community_mobile/features/garden/services/garden_api_service.dart';
import 'package:plant_community_mobile/features/home/home_page.dart';
import 'package:plant_community_mobile/features/my_plants/screens/care_list_screen.dart';
import 'package:plant_community_mobile/features/my_plants/screens/plant_screen.dart';
import 'package:plant_community_mobile/features/onboarding/onboarding_checklist_service.dart';
import 'package:plant_community_mobile/features/profile/edit_profile_screen.dart';
import 'package:plant_community_mobile/features/settings/settings_screen.dart';
import 'package:plant_community_mobile/features/scan/capture_steps.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/features/scan/scan_job_tracker.dart';
import 'package:plant_community_mobile/features/scan/scan_result_screen.dart';
import 'package:plant_community_mobile/features/scan/widgets/scan_job_pill.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/push_message_router_service.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';
import 'package:plant_community_mobile/shared/root_navigator.dart';

import '../features/events/support/event_builders.dart';
import '../features/events/support/fake_events_api.dart';
import '../features/events/support/form_app.dart'
    show aHostedEvent, fillIn, formOptions, formSlug, press, textOf, type;
import '../features/forum/support/forum_test_support.dart';
import '../features/scan/fake_scan_job_tracker.dart';
import '../features/garden/support/garden_test_support.dart';

import '../support/quiet_home.dart';

/// The reply_added/mention/answer_accepted shape from the backend's
/// `_build_payload` (`backend/apps/forum_host/notifications.py`) — all
/// values are strings, an FCM requirement.
const _samplePayload = RemoteMessage(
  data: {
    'topic_id': '42',
    'topic_title': 'Ferns',
    'post_id': '7',
    'actor_name': 'Alex',
    'event': 'reply_added',
  },
);

/// Drains SplashScreen's periodic progress timer AND its chained
/// `Future.delayed` settle step (30ms ticks to ~1.5s, then a further 300ms
/// before `context.go(AppRoutes.home)`). A single big `tester.pump(Duration)`
/// jump advances the fake clock and fires due timers, but does not reliably
/// force the router to rebuild in response to a `go()` triggered partway
/// through that jump — confirmed empirically (a deliberately-broken
/// implementation still passed the splash-race assertion under one big
/// pump, and only failed once the drain was split like this). Several
/// smaller pumps give each intermediate navigation its own settle-and-
/// rebuild cycle, matching the two-pump `pump(); pump(Duration(...))`
/// pattern this file and `app_router_test.dart` already use after every
/// single navigation.
Future<void> _drainSplashTimer(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

/// Restore-settle times (ms after launch) around SplashScreen's own
/// `go(home)`: its progress timer reaches 100 at ~1.5 s and the redirect
/// fires 300 ms later, so 1.5–1.8 s is the window where the service's
/// `go(home)` removes the splash route while it is still mounted (exit
/// transition) and its delayed redirect used to wipe the pushed page.
const _restoreSettleTimesMs = [
  600, 1200, 1500, 1650, 1750, 1800, 1850, 1950, 2100, 2400, //
];

/// Advances the fake clock in splash-tick-sized steps to [ms].
Future<void> _pumpUntil(WidgetTester tester, int ms) async {
  for (var t = 0; t < ms; t += 30) {
    await tester.pump(const Duration(milliseconds: 30));
  }
}

const _plantUuid = '6f1c2d3e-0000-4000-8000-000000000002';

/// The care-reminder shape from `garden_calendar.tasks` (todo 410): no
/// `topic_id`, so the forum parse alone would drop it.
RemoteMessage _carePush({
  String count = '2',
  String plant = _plantUuid,
  String? taskType,
  String? myPlants = '1',
}) => RemoteMessage(
  data: {
    'event': 'care_task_due',
    'care_task_uuid': '6f1c2d3e-0000-4000-8000-000000000001',
    'plant_uuid': plant,
    'count': count,
    'task_type': ?taskType,
    'my_plants': ?myPlants,
  },
);

/// What the My Plants pages read: an empty mirror for a signed-in uid.
List<Override> _myPlantsOverrides() {
  SharedPreferences.setMockInitialValues({});
  return [
    currentUserIdProvider.overrideWithValue('user-1'),
    firebaseFirestoreProvider.overrideWithValue(FakeFirebaseFirestore()),
  ];
}

Future<GoRouter> _pumpRouter(
  WidgetTester tester,
  ProviderContainer container,
) async {
  final router = container.read(appRouterProvider);
  container.listen(appRouterProvider, (_, _) {});
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pump();
  return router;
}

/// The app router with a care-tap router service over it.
Future<(GoRouter, PushMessageRouterService)> _startCare(
  WidgetTester tester, {
  AuthState auth = const AuthState(jwtToken: 'jwt'),
  RemoteMessage? initial,
  Stream<String?>? localTaps,
  String? localLaunchPayload,
}) async {
  final container = _careContainer(auth: auth, extra: _myPlantsOverrides());
  addTearDown(container.dispose);
  final router = await _pumpRouter(tester, container);
  final service = _TestablePushMessageRouterService(
    () => router,
    _FakeMessaging(initialMessage: initial),
    localTaps: localTaps,
    localLaunchPayload: localLaunchPayload,
  );
  addTearDown(service.detach);
  return (router, service);
}

Future<void> _settleTap(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// The top-most page's location (a pushed page included).
String _path(GoRouter router) => router.state.matchedLocation;

/// Signed in (the garden is a protected route) with a faked garden API.
ProviderContainer _careContainer({
  AuthState auth = const AuthState(jwtToken: 'jwt'),
  FakeAuthService? authService,
  FakeGardenApi? garden,
  List<Override> extra = const [],
}) => ProviderContainer(
  overrides: [
    ...quietHomeOverrides,
    ...extra,
    if (authService == null)
      authServiceProvider.overrideWithValue(auth)
    else
      authServiceProvider.overrideWith(() => authService),
    gardenApiProvider.overrideWithValue(garden ?? FakeGardenApi()),
    forumApiProvider.overrideWithValue(FakeForumApi()),
    forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
    // Signed in, Home (where splash lands) shows the onboarding card, which
    // would otherwise fetch over real Dio (todo 412).
    onboardingChecklistServiceProvider.overrideWith(_NoChecklist.new),
  ],
);

/// Signed in to Firebase at launch, with the JWT exchange still in flight:
/// `isAuthenticated` is false until [finishRestore] — the cold-start state
/// a tap that launches the app actually meets.
class _RestoringAuthService extends AuthService {
  @override
  FirebaseAuth get firebaseAuth => _FakeFirebaseAuth();

  @override
  AuthState build() => AuthState(firebaseUser: _FakeUser());

  void finishRestore() {
    state = state.copyWith(jwtToken: 'jwt');
  }
}

class _FakeFirebaseAuth extends Fake implements FirebaseAuth {
  @override
  Stream<User?> authStateChanges() => const Stream.empty();
}

class _FakeUser extends Fake implements User {
  // Read by the scan tracker, which the result screen now builds.
  @override
  String get uid => 'user-1';

  // Read by the Home tab's header and headline.
  @override
  String? get displayName => null;
}

/// Like [_careContainer], but the session is still being restored.
ProviderContainer _restoringCareContainer({
  List<Override> extra = const [],
  bool emptyPlants = true,
}) => ProviderContainer(
  overrides: [
    ...quietHomeOverrides,
    // This user has a uid, so Home reads their plants: an empty
    // Firestore, not the real one (which fails and is retried).
    if (emptyPlants)
      firebaseFirestoreProvider.overrideWithValue(FakeFirebaseFirestore()),
    ...extra,
    authServiceProvider.overrideWith(_RestoringAuthService.new),
    gardenApiProvider.overrideWithValue(FakeGardenApi()),
    forumApiProvider.overrideWithValue(FakeForumApi()),
    forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
    // A member with a uid has these looked for before an event is read.
    forumUnlockStoreProvider.overrideWithValue(FakeForumUnlockStore()),
    onboardingChecklistServiceProvider.overrideWith(_NoChecklist.new),
  ],
);

/// No onboarding checklist, without touching the network.
class _NoChecklist extends OnboardingChecklistService {
  @override
  Future<OnboardingChecklist?> build() async => null;
}

/// The scan-job push shape from the backend (Scan 2.0 C5).
const _scanPushPayload = RemoteMessage(
  data: {
    'event': 'scan_job_finished',
    'job_id': '3f1c2b4a-9d8e-4f7a-8b6c-5d4e3f2a1b09',
    'status': 'done',
  },
);

class _ScanApi extends ScanJobApi {
  _ScanApi() : super(ApiService(baseUrl: 'https://a.test'));

  @override
  Future<ScanJob> get(String id) => Completer<ScanJob>().future;
}

/// Answers with 3f1c2b4a-9d8e-4f7a-8b6c-5d4e3f2a1b09 finished, result and all.
class _DoneScanApi extends ScanJobApi {
  _DoneScanApi() : super(ApiService(baseUrl: 'https://a.test'));

  @override
  Future<ScanJob> get(String id) async => ScanJob(
    id: id,
    mode: ScanMode.diagnose,
    status: ScanJobStatus.done,
    chargedAs: 'diagnose',
    result: const ScanJobResult(
      plantName: 'Monstera',
      scientificName: 'Monstera deliciosa',
      confidence: 0.9,
      description: 'A climbing aroid.',
      diagnosis: ScanDiagnosis(state: 'healthy'),
    ),
    photos: const {},
    coverPhoto: null,
    createdAt: DateTime.utc(2026, 11, 2, 9, 30),
  );
}

void main() {
  group('careTargetOf task_type', () {
    Map<String, dynamic> push(
      String count, [
      String? type,
      String? myPlants = '1',
    ]) => {
      'event': 'care_task_due',
      'plant_uuid': _plantUuid,
      'count': count,
      'task_type': ?type,
      'my_plants': ?myPlants,
    };

    test('a watering or fertilizing push opens My Plants', () {
      expect(careTargetOf(push('1', 'watering')), myPlantPath(_plantUuid));
      expect(careTargetOf(push('1', 'fertilizing')), myPlantPath(_plantUuid));
      expect(careTargetOf(push('3', 'watering')), AppRoutes.careList);
      // A My Plants push from a server that sends no task_type.
      expect(careTargetOf(push('1')), myPlantPath(_plantUuid));
      expect(careTargetOf(push('1', '')), myPlantPath(_plantUuid));
    });

    test('another task type opens the Garden', () {
      expect(careTargetOf(push('1', 'pruning')), AppRoutes.garden);
      // Several tasks: only the first one's type is sent.
      expect(careTargetOf(push('2', 'harvesting')), AppRoutes.garden);
    });

    test('a garden-bed plant opens the Garden, not My Plants', () {
      // A bed plant is not in My Plants: its page would say "not found".
      expect(careTargetOf(push('1', 'watering', '0')), AppRoutes.garden);
      // Several tasks, the first a bed plant's: the Garden too.
      expect(careTargetOf(push('2', 'watering', '0')), AppRoutes.garden);
    });

    test('a push without my_plants (an older server) opens the Garden', () {
      // It cannot say the plant is a My Plants one; the Garden always
      // opens, as every care push did before My Plants.
      expect(careTargetOf(push('1', 'watering', null)), AppRoutes.garden);
      expect(careTargetOf(push('2', null, null)), AppRoutes.garden);
    });
  });

  group('scan_job_finished pushes (Scan 2.0 C5)', () {
    final scanApi = scanJobApiProvider.overrideWithValue(_ScanApi());
    // Home sits under the result; keep its allowance line off the network.
    final noAllowance = scanAllowanceProvider.overrideWith((ref) async => null);

    testWidgets('scan_job_finished warm tap pushes /scans/<id>', (
      tester,
    ) async {
      final container = _careContainer(extra: [scanApi, noAllowance]);
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump();
      final service = _TestablePushMessageRouterService(
        () => router,
        _FakeMessaging(),
      );
      addTearDown(service.detach);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(_scanPushPayload);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ScanResultScreen), findsOneWidget);
      expect(
        tester.widget<ScanResultScreen>(find.byType(ScanResultScreen)).jobId,
        '3f1c2b4a-9d8e-4f7a-8b6c-5d4e3f2a1b09',
      );
      await _drainSplashTimer(tester);
    });

    testWidgets('a warm tap on the already-open result does not stack a '
        'duplicate', (tester) async {
      final container = _careContainer(extra: [scanApi, noAllowance]);
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump();
      final service = _TestablePushMessageRouterService(
        () => router,
        _FakeMessaging(),
      );
      addTearDown(service.detach);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(_scanPushPayload);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      FirebaseMessagingPlatform.onMessageOpenedApp.add(_scanPushPayload);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Offstage routes count too: a stacked copy would sit underneath.
      expect(
        find.byType(ScanResultScreen, skipOffstage: false),
        findsOneWidget,
      );
      router.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(ScanResultScreen, skipOffstage: false), findsNothing);
      await _drainSplashTimer(tester);
    });

    testWidgets('a push-opened result over a ready tracker leaves no pill and '
        'marks the job viewed', (tester) async {
      final tracker = FakeScanJobTracker(
        ScanTrackerState(
          phase: TrackerPhase.ready,
          job: fakeScanJob(
            id: '3f1c2b4a-9d8e-4f7a-8b6c-5d4e3f2a1b09',
            status: ScanJobStatus.done,
          ),
          lastCapture: fakeCapture,
        ),
      );
      final container = _careContainer(
        extra: [
          scanJobApiProvider.overrideWithValue(_DoneScanApi()),
          noAllowance,
          scanJobTrackerProvider.overrideWith(() => tracker),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            builder: (context, child) => Stack(
              children: [
                child!,
                const Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: Material(
                    type: MaterialType.transparency,
                    child: ScanJobPill(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await _drainSplashTimer(tester);
      expect(find.text(ScanJobPill.readyCopy), findsOneWidget);
      final service = _TestablePushMessageRouterService(
        () => router,
        _FakeMessaging(),
      );
      addTearDown(service.detach);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(_scanPushPayload);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(find.byType(ScanResultScreen), findsOneWidget);
      expect(find.text('Monstera'), findsOneWidget);
      expect(find.text(ScanJobPill.readyCopy), findsNothing);
      expect(tracker.calls, ['viewed:3f1c2b4a-9d8e-4f7a-8b6c-5d4e3f2a1b09']);
    });

    testWidgets(
      'cold start goes home then pushes /scans/<id> after auth restore',
      (tester) async {
        final container = _restoringCareContainer(
          extra: [scanApi, noAllowance],
        );
        addTearDown(container.dispose);
        final router = container.read(appRouterProvider);
        container.listen(appRouterProvider, (_, _) {});
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pump();
        final service = _TestablePushMessageRouterService(
          () => router,
          _FakeMessaging(initialMessage: _scanPushPayload),
          awaitAuthRestore: container.read(authRestoreWaiterProvider),
        );
        addTearDown(service.detach);

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        // Restore still in flight: nothing pushed, no login detour.
        expect(find.byType(ScanResultScreen), findsNothing);
        expect(find.byType(LoginScreen), findsNothing);

        await _drainSplashTimer(tester);
        (container.read(authServiceProvider.notifier) as _RestoringAuthService)
            .finishRestore();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.byType(ScanResultScreen), findsOneWidget);
        expect(find.byType(LoginScreen), findsNothing);
        // Home sits underneath: popping the result lands on it.
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(ScanResultScreen), findsNothing);
        expect(find.byType(HomePage), findsOneWidget);
      },
    );

    for (final ms in _restoreSettleTimesMs) {
      testWidgets('a cold-start scan push opens the result when the session '
          'restore settles at $ms ms', (tester) async {
        final container = _restoringCareContainer(
          extra: [scanApi, noAllowance],
        );
        addTearDown(container.dispose);
        final router = await _pumpRouter(tester, container);
        final service = _TestablePushMessageRouterService(
          () => router,
          _FakeMessaging(initialMessage: _scanPushPayload),
          awaitAuthRestore: container.read(authRestoreWaiterProvider),
        );
        addTearDown(service.detach);

        await _pumpUntil(tester, ms);
        (container.read(authServiceProvider.notifier) as _RestoringAuthService)
            .finishRestore();
        await _settleTap(tester);
        await _drainSplashTimer(tester);

        expect(find.byType(ScanResultScreen), findsOneWidget);
      });
    }

    testWidgets('missing job_id does nothing', (tester) async {
      final container = _careContainer(extra: [scanApi, noAllowance]);
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump();
      final service = _TestablePushMessageRouterService(
        () => router,
        _FakeMessaging(),
      );
      addTearDown(service.detach);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(
        const RemoteMessage(data: {'event': 'scan_job_finished'}),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ScanResultScreen), findsNothing);
      await _drainSplashTimer(tester);
    });

    testWidgets('a job_id that is not a UUID does nothing', (tester) async {
      final container = _careContainer(extra: [scanApi, noAllowance]);
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider);
      container.listen(appRouterProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump();
      final service = _TestablePushMessageRouterService(
        () => router,
        _FakeMessaging(),
      );
      addTearDown(service.detach);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(
        const RemoteMessage(
          data: {
            'event': 'scan_job_finished',
            'job_id': 'not-a-uuid',
            'status': 'done',
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(ScanResultScreen), findsNothing);
      await _drainSplashTimer(tester);
    });
  });

  group('care_task_due pushes (My Plants slice 3)', () {
    testWidgets('care push with one plant opens the plant', (tester) async {
      final (router, _) = await _startCare(tester);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(_carePush(count: '1'));
      await _settleTap(tester);

      expect(_path(router), myPlantPath(_plantUuid));
      expect(find.byType(PlantScreen), findsOneWidget);
      await _drainSplashTimer(tester);
    });

    testWidgets('care push with count 2 opens the care list', (tester) async {
      final (router, _) = await _startCare(tester);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(_carePush());
      await _settleTap(tester);

      expect(_path(router), AppRoutes.careList);
      expect(find.byType(CareListScreen), findsOneWidget);
      await _drainSplashTimer(tester);
    });

    testWidgets('a pruning care push opens the Garden', (tester) async {
      final (router, _) = await _startCare(tester);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(
        _carePush(count: '1', taskType: 'pruning'),
      );
      await _settleTap(tester);

      expect(_path(router), AppRoutes.garden);
      await _drainSplashTimer(tester);
    });

    testWidgets('a care push without a well-formed plant opens the care '
        'list', (tester) async {
      final (router, _) = await _startCare(tester);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(
        _carePush(count: '1', plant: 'not-a-uuid/../x'),
      );
      await _settleTap(tester);

      expect(_path(router), AppRoutes.careList);
      await _drainSplashTimer(tester);
    });

    testWidgets(
      'a cold-start pruning tap opens the Garden, not the login page',
      (tester) async {
        final (router, _) = await _startCare(
          tester,
          initial: _carePush(count: '1', taskType: 'pruning'),
        );

        await _settleTap(tester);
        expect(_path(router), AppRoutes.garden);

        await _drainSplashTimer(tester);
        expect(_path(router), AppRoutes.garden);
      },
    );

    testWidgets(
      'a cold-start care tap opens the plant and survives the splash redirect',
      (tester) async {
        final (router, _) = await _startCare(
          tester,
          initial: _carePush(count: '1'),
        );

        await _settleTap(tester);
        expect(_path(router), myPlantPath(_plantUuid));

        // Past splash's own ~1.8 s go(home): the plant must still be up.
        await _drainSplashTimer(tester);
        expect(_path(router), myPlantPath(_plantUuid));
      },
    );

    testWidgets(
      'a cold-start care tap waits for the launch session restore instead '
      'of bouncing to login',
      (tester) async {
        final container = _restoringCareContainer(
          extra: _myPlantsOverrides(),
          emptyPlants: false,
        );
        addTearDown(container.dispose);
        final router = await _pumpRouter(tester, container);

        final service = _TestablePushMessageRouterService(
          () => router,
          _FakeMessaging(initialMessage: _carePush(count: '1')),
          awaitAuthRestore: container.read(authRestoreWaiterProvider),
        );
        addTearDown(service.detach);

        await _settleTap(tester);
        // Restore still in flight: nothing pushed yet, so no login detour.
        expect(find.byType(LoginScreen), findsNothing);
        expect(_path(router), isNot(myPlantPath(_plantUuid)));

        await _drainSplashTimer(tester);
        (container.read(authServiceProvider.notifier) as _RestoringAuthService)
            .finishRestore();
        await _settleTap(tester);

        expect(_path(router), myPlantPath(_plantUuid));
        expect(find.byType(LoginScreen), findsNothing);
      },
    );

    testWidgets('a care tap while the plant is open does not stack a second '
        'copy', (tester) async {
      final (router, _) = await _startCare(tester);

      FirebaseMessagingPlatform.onMessageOpenedApp.add(_carePush(count: '1'));
      await _settleTap(tester);
      final depth = router.routerDelegate.currentConfiguration.matches.length;

      FirebaseMessagingPlatform.onMessageOpenedApp.add(_carePush(count: '1'));
      await _settleTap(tester);

      expect(_path(router), myPlantPath(_plantUuid));
      expect(router.routerDelegate.currentConfiguration.matches.length, depth);
      await _drainSplashTimer(tester);
    });

    testWidgets('a care tap while signed out lands on login', (tester) async {
      await _startCare(tester, auth: const AuthState());

      FirebaseMessagingPlatform.onMessageOpenedApp.add(_carePush(count: '1'));
      await _settleTap(tester);

      expect(find.byType(LoginScreen), findsOneWidget);
      await _drainSplashTimer(tester);
    });

    testWidgets('local tap opens the plant', (tester) async {
      final taps = StreamController<String?>.broadcast();
      addTearDown(taps.close);
      final (router, _) = await _startCare(tester, localTaps: taps.stream);

      taps.add('my-plants/$_plantUuid');
      await _settleTap(tester);

      expect(_path(router), myPlantPath(_plantUuid));
      expect(find.byType(PlantScreen), findsOneWidget);
      await _drainSplashTimer(tester);
    });

    testWidgets('a local tap that launched the app opens the plant past the '
        'splash redirect', (tester) async {
      final (router, _) = await _startCare(
        tester,
        localLaunchPayload: 'my-plants/$_plantUuid',
      );

      await _settleTap(tester);
      await _drainSplashTimer(tester);

      expect(_path(router), myPlantPath(_plantUuid));
    });

    for (final ms in _restoreSettleTimesMs) {
      testWidgets('a local launch tap opens the plant when the session '
          'restore settles at $ms ms', (tester) async {
        // _myPlantsOverrides brings its own Firestore.
        final container = _restoringCareContainer(
          extra: _myPlantsOverrides(),
          emptyPlants: false,
        );
        addTearDown(container.dispose);
        final router = await _pumpRouter(tester, container);
        final service = _TestablePushMessageRouterService(
          () => router,
          _FakeMessaging(),
          awaitAuthRestore: container.read(authRestoreWaiterProvider),
          localLaunchPayload: 'my-plants/$_plantUuid',
        );
        addTearDown(service.detach);

        await _pumpUntil(tester, ms);
        (container.read(authServiceProvider.notifier) as _RestoringAuthService)
            .finishRestore();
        await _settleTap(tester);
        await _drainSplashTimer(tester);

        expect(_path(router), myPlantPath(_plantUuid));
      });

      testWidgets('a cold-start care push opens the plant when the session '
          'restore settles at $ms ms', (tester) async {
        // _myPlantsOverrides brings its own Firestore.
        final container = _restoringCareContainer(
          extra: _myPlantsOverrides(),
          emptyPlants: false,
        );
        addTearDown(container.dispose);
        final router = await _pumpRouter(tester, container);
        final service = _TestablePushMessageRouterService(
          () => router,
          _FakeMessaging(initialMessage: _carePush(count: '1')),
          awaitAuthRestore: container.read(authRestoreWaiterProvider),
        );
        addTearDown(service.detach);

        await _pumpUntil(tester, ms);
        (container.read(authServiceProvider.notifier) as _RestoringAuthService)
            .finishRestore();
        await _settleTap(tester);
        await _drainSplashTimer(tester);

        expect(_path(router), myPlantPath(_plantUuid));
      });
    }

    testWidgets('a malformed local payload goes nowhere', (tester) async {
      final taps = StreamController<String?>.broadcast();
      addTearDown(taps.close);
      final (router, _) = await _startCare(tester, localTaps: taps.stream);

      for (final payload in [
        null,
        '',
        'my-plants/not-a-uuid',
        'forum/$_plantUuid',
        'my-plants/$_plantUuid/../x',
      ]) {
        taps.add(payload);
        await _settleTap(tester);
      }

      expect(_path(router), isNot(startsWith(AppRoutes.myPlants)));
      await _drainSplashTimer(tester);
    });

    test('waitForAuthRestore returns at once when there is nothing to '
        'restore, and gives up after its timeout', () async {
      final signedOut = ProviderContainer(
        overrides: [authServiceProvider.overrideWithValue(const AuthState())],
      );
      addTearDown(signedOut.dispose);
      await signedOut.read(authRestoreWaiterProvider)();

      final restoring = ProviderContainer(
        overrides: [
          authServiceProvider.overrideWith(_RestoringAuthService.new),
        ],
      );
      addTearDown(restoring.dispose);
      final waiter = restoring.read(
        Provider(
          (ref) =>
              () => waitForAuthRestore(
                ref,
                timeout: const Duration(milliseconds: 50),
              ),
        ),
      );
      final stopwatch = Stopwatch()..start();
      await waiter();
      expect(
        stopwatch.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 50)),
      );
    });

    test('authRestoreSettled: only a Firebase user with no JWT and no error '
        'is still restoring', () {
      expect(authRestoreSettled(const AuthState()), isTrue);
      expect(authRestoreSettled(const AuthState(jwtToken: 'jwt')), isTrue);
      expect(authRestoreSettled(AuthState(firebaseUser: _FakeUser())), isFalse);
      expect(
        authRestoreSettled(
          AuthState(firebaseUser: _FakeUser(), error: 'exchange failed'),
        ),
        isTrue,
      );
    });
  });

  group('PushMessageRouterService', () {
    testWidgets(
      'a warm-resume tap (onMessageOpenedApp) routes to the topic and post',
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            authServiceProvider.overrideWithValue(const AuthState()),
            forumApiProvider.overrideWithValue(
              FakeForumApi()..topicDetail = topicDetail(id: 42, title: 'Ferns'),
            ),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
          ],
        );
        addTearDown(container.dispose);
        final router = container.read(appRouterProvider);
        // appRouterProvider is autoDispose; a bare container.read has no
        // persistent subscription, so it can be disposed between pump
        // cycles and a later navigation's redirect throws. Matches
        // app_router_test.dart's precedent for any test that navigates.
        container.listen(appRouterProvider, (_, _) {});

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pump();

        final service = _TestablePushMessageRouterService(
          () => router,
          _FakeMessaging(),
        );
        addTearDown(service.detach);

        FirebaseMessagingPlatform.onMessageOpenedApp.add(_samplePayload);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.byType(ForumThreadScreen), findsOneWidget);
        final thread = tester.widget<ForumThreadScreen>(
          find.byType(ForumThreadScreen),
        );
        expect(thread.topicId, 42);
        expect(thread.highlightPostId, 7);

        // Drain SplashScreen's still-pending timer so it doesn't outlive
        // the widget tree (matches app_router_test.dart's convention).
        await _drainSplashTimer(tester);
      },
    );

    testWidgets(
      'a cold-start tap (getInitialMessage) routes to the topic and post, '
      "and survives splash screen's own timer-driven redirect to home",
      (tester) async {
        final container = ProviderContainer(
          overrides: [
            authServiceProvider.overrideWithValue(const AuthState()),
            forumApiProvider.overrideWithValue(
              FakeForumApi()..topicDetail = topicDetail(id: 42, title: 'Ferns'),
            ),
            forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
          ],
        );
        addTearDown(container.dispose);
        final router = container.read(appRouterProvider);
        container.listen(appRouterProvider, (_, _) {});

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        // One frame: SplashScreen mounts and its ~1.8s progress timer starts
        // ticking toward its own `go(home)` — the race this test exists to
        // catch.
        await tester.pump();

        final service = _TestablePushMessageRouterService(
          () => router,
          _FakeMessaging(initialMessage: _samplePayload),
        );
        addTearDown(service.detach);

        // Let the faked getInitialMessage() future resolve and the
        // resulting navigation run.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        // First assertion: navigation happened immediately. A naive test
        // that only checked this would pass even on a broken
        // implementation that skips the pre-emptive `go(home)` — splash's
        // timer hasn't reached ~1.8s yet at this point either way.
        expect(find.byType(ForumThreadScreen), findsOneWidget);
        final thread = tester.widget<ForumThreadScreen>(
          find.byType(ForumThreadScreen),
        );
        expect(thread.topicId, 42);
        expect(thread.highlightPostId, 7);

        // Second assertion — this is what actually catches the splash-race
        // bug: drain well past splash's ~1.8s timer. A broken
        // implementation lets splash's still-alive timer fire here and
        // wipe the pushed route back to `/home`; the fix pre-empts it with
        // its own `go(home)`, which disposes SplashScreen (cancelling its
        // timer) before the topic route is pushed on top. Verified
        // empirically by temporarily removing the fix's `go(home)` call —
        // this assertion then fails, as intended.
        await _drainSplashTimer(tester);
        expect(find.byType(ForumThreadScreen), findsOneWidget);
      },
    );

    group('payload edge cases', () {
      testWidgets(
        'a moderation_decided-shaped payload (no post_id key) routes to '
        'the topic without a postId query param',
        (tester) async {
          final container = ProviderContainer(
            overrides: [
              authServiceProvider.overrideWithValue(const AuthState()),
              forumApiProvider.overrideWithValue(
                FakeForumApi()
                  ..topicDetail = topicDetail(id: 42, title: 'Ferns'),
              ),
              forumSyncStoreProvider.overrideWithValue(
                InMemoryForumSyncStore(),
              ),
            ],
          );
          addTearDown(container.dispose);
          final router = container.read(appRouterProvider);
          container.listen(appRouterProvider, (_, _) {});

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );
          await tester.pump();

          final service = _TestablePushMessageRouterService(
            () => router,
            _FakeMessaging(),
          );
          addTearDown(service.detach);

          FirebaseMessagingPlatform.onMessageOpenedApp.add(
            const RemoteMessage(
              data: {
                'topic_id': '42',
                'status': 'approved',
                'obj_id': '99',
                'event': 'moderation_decided',
              },
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          expect(find.byType(ForumThreadScreen), findsOneWidget);
          final thread = tester.widget<ForumThreadScreen>(
            find.byType(ForumThreadScreen),
          );
          expect(thread.topicId, 42);
          expect(thread.highlightPostId, isNull);

          await _drainSplashTimer(tester);
        },
      );

      testWidgets(
        'an unparseable topic_id does not navigate at all (silent no-op, '
        'not a crash)',
        (tester) async {
          final container = ProviderContainer(
            overrides: [
              authServiceProvider.overrideWithValue(const AuthState()),
              forumApiProvider.overrideWithValue(FakeForumApi()),
              forumSyncStoreProvider.overrideWithValue(
                InMemoryForumSyncStore(),
              ),
            ],
          );
          addTearDown(container.dispose);
          final router = container.read(appRouterProvider);
          container.listen(appRouterProvider, (_, _) {});

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );
          await tester.pump();

          final service = _TestablePushMessageRouterService(
            () => router,
            _FakeMessaging(),
          );
          addTearDown(service.detach);

          FirebaseMessagingPlatform.onMessageOpenedApp.add(
            const RemoteMessage(
              data: {
                'status': 'approved',
                'obj_id': '99',
                'event': 'moderation_decided',
              },
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          expect(find.byType(ForumThreadScreen), findsNothing);

          await _drainSplashTimer(tester);
        },
      );

      testWidgets(
        'a post_rejected tap (empty topic_id: the thread was deleted) opens '
        'nothing (2026-12-15)',
        (tester) async {
          final container = ProviderContainer(
            overrides: [
              authServiceProvider.overrideWithValue(const AuthState()),
              forumApiProvider.overrideWithValue(FakeForumApi()),
              forumSyncStoreProvider.overrideWithValue(
                InMemoryForumSyncStore(),
              ),
            ],
          );
          addTearDown(container.dispose);
          final router = container.read(appRouterProvider);
          container.listen(appRouterProvider, (_, _) {});

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(routerConfig: router),
            ),
          );
          await tester.pump();

          final service = _TestablePushMessageRouterService(
            () => router,
            _FakeMessaging(),
          );
          addTearDown(service.detach);
          final before = router.routerDelegate.currentConfiguration.uri;
          var navigations = 0;
          void countNavigation() => navigations++;
          router.routerDelegate.addListener(countNavigation);
          addTearDown(
            () => router.routerDelegate.removeListener(countNavigation),
          );

          FirebaseMessagingPlatform.onMessageOpenedApp.add(
            const RemoteMessage(
              data: {
                'event': 'post_rejected',
                'topic_id': '',
                'post_id': '',
                'topic_title': 'Held topic',
              },
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          // No navigation at all: not to a thread, not anywhere.
          expect(navigations, 0);
          expect(router.routerDelegate.currentConfiguration.uri, before);
          expect(find.byType(ForumThreadScreen), findsNothing);

          await _drainSplashTimer(tester);
        },
      );
    });
  });

  _eventPushTests();
  _coveredTabsTests();

  group('pushBackgroundMessageHandler', () {
    test('completes without throwing', () async {
      await expectLater(
        pushBackgroundMessageHandler(
          const RemoteMessage(data: {'topic_id': '42'}),
        ),
        completes,
      );
    });
  });
}

/// Overrides [PushMessageRouterService.messaging] test seam, mirroring
/// `push_registration_service_test.dart`'s `_TestablePushRegistrationService`.
class _TestablePushMessageRouterService extends PushMessageRouterService {
  _TestablePushMessageRouterService(
    super.routerAccessor,
    this._messaging, {
    super.awaitAuthRestore,
    super.isEventInView,
    super.refreshEvent,
    super.isConsentRequired,
    super.tell,
    super.localTaps,
    super.localLaunchPayload,
  });

  final FirebaseMessaging _messaging;

  @override
  FirebaseMessaging get messaging => _messaging;
}

/// Hand-rolled fake (no mocking library in this suite): only
/// [getInitialMessage] is implemented; anything else is a loud
/// [NoSuchMethodError] via [noSuchMethod].
class _FakeMessaging implements FirebaseMessaging {
  _FakeMessaging({this.initialMessage, this.launch});

  final RemoteMessage? initialMessage;

  /// In place of [initialMessage], when it is to come later.
  final Future<RemoteMessage?>? launch;

  @override
  Future<RemoteMessage?> getInitialMessage() async => launch ?? initialMessage;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A page that does not let itself be closed.
class _Refusal implements PopEntry<Object?> {
  _Refusal(this.onRefused);

  final VoidCallback onRefused;

  @override
  final canPopNotifier = ValueNotifier(false);

  @override
  void onPopInvoked(bool didPop) => onPopInvokedWithResult(didPop, null);

  @override
  void onPopInvokedWithResult(bool didPop, Object? result) => onRefused();
}

const _slug = 'riverside-market-ab12cd';
const _saturday = '6f1c2d3e-0000-4000-8000-00000000000a';
const _nextSaturday = '6f1c2d3e-0000-4000-8000-00000000000b';

/// What `events_host` sends: a `type`, and no `event`.
RemoteMessage _eventPush({
  Object? slug = _slug,
  String? date = _saturday,
  String kind = 'cancelled',
  String? id,
}) => RemoteMessage(
  messageId: id,
  data: {
    'type': 'event_notice',
    'event_slug': ?slug,
    'kind': kind,
    'event_date': ?date,
  },
);

/// The event on two Saturdays, the first of them [cancelled] or not.
EventDetail _market({bool cancelled = false}) => aMockEvent(
  slug: _slug,
  upcoming: [
    for (final (uuid, day) in [
      (_saturday, '2027-01-02'),
      (_nextSaturday, '2027-01-09'),
    ])
      aMockDate(
        uuid,
        start: '${day}T09:00',
        end: '${day}T15:00',
        cancelled: cancelled && uuid == _saturday,
        attending: 3,
      ),
  ],
);

List<Override> _eventOverrides([FakeEventsApi? api]) => [
  eventsTestOverride(api ?? (FakeEventsApi()..detailResult = _market())),
  viewerZoneProvider.overrideWith((ref) async => 'America/Edmonton'),
];

typedef _EventApp = ({
  ProviderContainer container,
  GoRouter router,
  List<String> told,
});

const _finishFirst = 'Finish here first, then find it under Events.';
const _finishFirstForum = 'Finish here first, then find it under Forum.';

/// The app with [initial] as the message that launched it.
Future<_EventApp> _startEvents(
  WidgetTester tester, {
  RemoteMessage? initial,
  AuthState auth = const AuthState(jwtToken: 'jwt'),
  FakeAuthService? authService,
  FakeEventsApi? events,
  bool isRestoring = false,
  List<Override> extra = const [],
}) async {
  final overrides = [..._eventOverrides(events), ...extra];
  final container = isRestoring
      ? _restoringCareContainer(extra: overrides)
      : _careContainer(auth: auth, authService: authService, extra: overrides);
  addTearDown(container.dispose);
  final router = await _pumpRouter(tester, container);
  final told = <String>[];
  final service = _TestablePushMessageRouterService(
    () => router,
    _FakeMessaging(initialMessage: initial),
    awaitAuthRestore: container.read(authRestoreWaiterProvider),
    isEventInView: container.read(shownEventProvider.notifier).isShowing,
    refreshEvent: container.read(refreshEventProvider),
    isConsentRequired: () =>
        container.read(authServiceProvider).consentRequired,
    tell: told.add,
  );
  addTearDown(service.detach);
  return (container: container, router: router, told: told);
}

/// The app past its splash, on Home.
Future<_EventApp> _openApp(
  WidgetTester tester, {
  AuthState auth = const AuthState(jwtToken: 'jwt'),
  FakeAuthService? authService,
  FakeEventsApi? events,
  List<Override> extra = const [],
}) async {
  final app = await _startEvents(
    tester,
    auth: auth,
    authService: authService,
    events: events,
    extra: extra,
  );
  await _drainSplashTimer(tester);
  expect(find.byType(HomePage), findsOneWidget);
  return app;
}

/// Ends the retries that the forum's page leaves pending.
Future<void> _close(WidgetTester tester, _EventApp app) async {
  await tester.pumpWidget(const SizedBox());
  app.container.dispose();
}

Future<void> _tapPush(WidgetTester tester, RemoteMessage message) async {
  FirebaseMessagingPlatform.onMessageOpenedApp.add(message);
  await _settleTap(tester);
  // The first page of a tab is offstage until its transition has started.
  await _settleTap(tester);
}

/// The address and the date of the last event asked for.
List<Object?> _askedFor(_EventApp app) =>
    (app.container.read(eventsApiProvider) as FakeEventsApi)
        .callsTo('detail')
        .last
        .args;

String _address(GoRouter router) => router.state.uri.toString();

/// Every event page, also those under others.
List<EventScreen> _eventPages(WidgetTester tester) => tester
    .widgetList<EventScreen>(find.byType(EventScreen, skipOffstage: false))
    .toList();

/// The app with a changed form for a new event, or for one that is there, over
/// the tabs.
Future<(_EventApp, FakeEventsApi)> _openForm(
  WidgetTester tester, {
  required bool isNew,
  List<Override> extra = const [],
}) async {
  tester.view
    ..physicalSize = const Size(402, 2600)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = FakeEventsApi()
    ..optionsResult = formOptions
    ..detailResult = aHostedEvent();
  final app = await _openApp(tester, events: api, extra: extra);
  if (!isNew) {
    unawaited(app.router.push(eventPath(formSlug)));
    await _settleTap(tester);
  }
  unawaited(app.router.push(isNew ? newEventPath : editEventPath(formSlug)));
  await _settleTap(tester);
  await _settleTap(tester);
  if (isNew) await fillIn(tester);
  await type(tester, 'Name', 'Northside Winter Market');
  return (app, api);
}

/// A tap of any kind with a page over the tabs.
void _coveredTabsTests() {
  group('over the tabs', () {
    for (final isNew in [true, false]) {
      final form = isNew ? 'a new' : 'an edited';
      for (final (kind, message, text) in [
        ('a forum', _samplePayload, _finishFirstForum),
        ('an event', _eventPush(), _finishFirst),
      ]) {
        testWidgets('$kind push leaves the form of $form event, which then '
            'saves', (tester) async {
          final (app, api) = await _openForm(tester, isNew: isNew);
          final at = _address(app.router);

          await _tapPush(tester, message);
          await _tapPush(tester, message);
          expect(tester.takeException(), isNull);
          expect(app.told, [text, text]);
          expect(_address(app.router), at);
          expect(find.byType(EventFormScreen), findsOneWidget);
          expect(textOf(tester, 'Name'), 'Northside Winter Market');
          expect(
            find.byType(ForumThreadScreen, skipOffstage: false),
            findsNothing,
          );

          await press(
            tester,
            find.text(isNew ? 'Publish event' : 'Save changes'),
          );
          await _settleTap(tester);
          final sent = api.callsTo(isNew ? 'create' : 'update').single.args;
          expect(
            sent.whereType<Map<String, Object?>>().single['title'],
            'Northside Winter Market',
          );
          expect(find.byType(EventFormScreen), findsNothing);
          expect(app.router.state.uri.path, eventPath(formSlug));
          expect(_eventPages(tester), hasLength(1));
          app.router.pop();
          await _settleTap(tester);
          expect(find.byType(HomePage), findsOneWidget);
          expect(tester.takeException(), isNull);
          await _close(tester, app);
        });
      }
    }

    // These pages are not inside the tabs.
    for (final (kind, message, path) in [
      (
        'a scan',
        _scanPushPayload,
        scanResultPath('3f1c2b4a-9d8e-4f7a-8b6c-5d4e3f2a1b09'),
      ),
      (
        'a care',
        const RemoteMessage(
          data: {'event': careTaskDueEvent, 'my_plants': '1'},
        ),
        AppRoutes.careList,
      ),
      (
        'a plant care',
        const RemoteMessage(
          data: {
            'event': careTaskDueEvent,
            'my_plants': '1',
            'plant_uuid': _saturday,
          },
        ),
        myPlantPath(_saturday),
      ),
      (
        'a garden care',
        const RemoteMessage(data: {'event': careTaskDueEvent}),
        AppRoutes.garden,
      ),
    ]) {
      testWidgets('$kind push opens over the form, which is there after', (
        tester,
      ) async {
        final (app, _) = await _openForm(
          tester,
          isNew: true,
          extra: [
            ..._myPlantsOverrides(),
            scanJobApiProvider.overrideWithValue(_ScanApi()),
          ],
        );
        await _tapPush(tester, message);
        expect(tester.takeException(), isNull);
        expect(_path(app.router), path);
        app.router.pop();
        await _settleTap(tester);
        expect(find.byType(EventFormScreen), findsOneWidget);
        expect(textOf(tester, 'Name'), 'Northside Winter Market');
        expect(app.told, isEmpty);
        await _close(tester, app);
      });
    }

    testWidgets('Settings is closed for a forum push', (tester) async {
      final app = await _openApp(tester);
      unawaited(app.router.push(AppRoutes.settings));
      await _settleTap(tester);

      await _tapPush(tester, _samplePayload);
      await _settleTap(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(ForumThreadScreen), findsOneWidget);
      expect(find.byType(SettingsScreen, skipOffstage: false), findsNothing);
      expect(app.told, isEmpty);
      app.router.pop();
      await _settleTap(tester);
      expect(find.byType(HomePage), findsOneWidget);
      await _close(tester, app);
    });

    testWidgets('with no tabs under Settings, a forum push opens over it', (
      tester,
    ) async {
      final app = await _openApp(tester);
      app.router.go(AppRoutes.settings);
      await _settleTap(tester);
      await _tapPush(tester, _samplePayload);
      expect(find.byType(ForumThreadScreen), findsOneWidget);
      expect(app.told, isEmpty);
      app.router.pop();
      await _settleTap(tester);
      expect(find.byType(SettingsScreen), findsOneWidget);
      await _close(tester, app);
    });

    testWidgets('a forum push leaves the consent sheet alone', (tester) async {
      final auth = FakeAuthService(
        loggedIn: false,
        initial: const AuthState(consentRequired: true),
      );
      final app = await _openApp(tester, authService: auth);
      unawaited(app.router.push(AppRoutes.settings));
      await _settleTap(tester);
      unawaited(showConsentSheet(rootNavigatorKey.currentContext!));
      await _settleTap(tester);
      await _tapPush(tester, _samplePayload);
      expect(auth.declineTermsCalls, 0);
      expect(find.byType(ConsentSheet), findsOneWidget);
      expect(find.byType(SettingsScreen), findsOneWidget);
      await _close(tester, app);
    });

    testWidgets('a forum push opens over a post being written, which is there '
        'after', (tester) async {
      final app = await _openApp(tester);
      app.router.go(AppRoutes.forum);
      await _settleTap(tester);
      unawaited(
        app.router.pushNamed(
          'forumCompose',
          extra: const ForumComposeArgs.reply(topicId: 10),
        ),
      );
      await _settleTap(tester);
      await tester.enterText(find.byType(TextField).first, 'Half a reply');

      await _tapPush(tester, _samplePayload);
      expect(find.byType(ForumThreadScreen), findsOneWidget);
      expect(app.told, isEmpty);
      app.router.pop();
      await _settleTap(tester);
      expect(find.byType(ForumComposerScreen), findsOneWidget);
      expect(find.text('Half a reply'), findsOneWidget);
      await _close(tester, app);
    });

    testWidgets('a forum push opens under a dialog over a tab', (tester) async {
      final app = await _openApp(tester);
      unawaited(
        showDialog<void>(
          context: rootNavigatorKey.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Half-written')),
        ),
      );
      await _settleTap(tester);
      await _tapPush(tester, _samplePayload);
      expect(find.text('Half-written'), findsOneWidget);
      expect(
        find.byType(ForumThreadScreen, skipOffstage: false),
        findsOneWidget,
      );
      expect(app.told, isEmpty);
      await _close(tester, app);
    });
  });
}

void _eventPushTests() {
  group('event notices', () {
    for (final ms in _restoreSettleTimesMs) {
      testWidgets('closed_app_opens_the_event_once, with the session back at '
          '$ms ms', (tester) async {
        final app = await _startEvents(
          tester,
          initial: _eventPush(),
          isRestoring: true,
        );
        // The same message also arrives as an opened one.
        await _tapPush(tester, _eventPush());
        expect(find.byType(EventScreen), findsNothing);

        await _pumpUntil(tester, ms);
        (app.container.read(authServiceProvider.notifier)
                as _RestoringAuthService)
            .finishRestore();
        await _settleTap(tester);
        await _drainSplashTimer(tester);

        expect(_address(app.router), '/events/$_slug?date=$_saturday');
        expect(_eventPages(tester), hasLength(1));
        // Home is underneath.
        app.router.pop();
        await _settleTap(tester);
        expect(find.byType(EventScreen), findsNothing);
        expect(find.byType(HomePage), findsOneWidget);
      });
    }

    testWidgets('a launch message that comes after the same opened one opens '
        'nothing more', (tester) async {
      final container = _careContainer(extra: _eventOverrides());
      addTearDown(container.dispose);
      final router = await _pumpRouter(tester, container);
      final launch = Completer<RemoteMessage?>();
      final service = _TestablePushMessageRouterService(
        () => router,
        _FakeMessaging(launch: launch.future),
        isEventInView: container.read(shownEventProvider.notifier).isShowing,
      );
      addTearDown(service.detach);

      await _tapPush(tester, _eventPush());
      launch.complete(_eventPush());
      await _settleTap(tester);
      await _drainSplashTimer(tester);

      expect(_eventPages(tester), hasLength(1));
      router.pop();
      await _settleTap(tester);
      expect(find.byType(HomePage), findsOneWidget);
    });

    testWidgets('opens signed out too, as a forum push does', (tester) async {
      final app = await _startEvents(
        tester,
        initial: _eventPush(),
        auth: const AuthState(),
      );
      await _settleTap(tester);
      await _drainSplashTimer(tester);
      expect(_address(app.router), '/events/$_slug?date=$_saturday');
      expect(find.byType(LoginScreen), findsNothing);
    });

    testWidgets('every kind opens the event', (tester) async {
      final app = await _openApp(tester);
      for (final kind in ['cancelled', 'changed', 'restored', 'some_new_one']) {
        await _tapPush(tester, _eventPush(kind: kind));
        expect(_address(app.router), '/events/$_slug?date=$_saturday');
        app.router.pop();
        await _settleTap(tester);
        expect(find.byType(EventScreen), findsNothing);
      }
    });

    testWidgets('already_on_it_does_not_stack', (tester) async {
      final app = await _openApp(tester);
      await _tapPush(tester, _eventPush());
      expect(_eventPages(tester), hasLength(1));

      await _tapPush(tester, _eventPush());
      // Without a date it is about the event on screen, whatever its date.
      await _tapPush(tester, _eventPush(date: null));

      expect(_eventPages(tester), hasLength(1));
      expect(_address(app.router), '/events/$_slug?date=$_saturday');
    });

    testWidgets('two taps before the page is there open it once', (
      tester,
    ) async {
      await _openApp(tester);
      FirebaseMessagingPlatform.onMessageOpenedApp.add(_eventPush());
      await _tapPush(tester, _eventPush());
      expect(_eventPages(tester), hasLength(1));
    });

    testWidgets('same_event_other_date_opens_it', (tester) async {
      final app = await _openApp(tester);
      await _tapPush(tester, _eventPush());
      await _tapPush(tester, _eventPush(date: _nextSaturday));

      expect(_address(app.router), '/events/$_slug?date=$_nextSaturday');
      expect(_eventPages(tester), hasLength(2));
      app.router.pop();
      await _settleTap(tester);
      expect(_address(app.router), '/events/$_slug?date=$_saturday');
    });

    testWidgets('an event in another tab is opened', (tester) async {
      final app = await _openApp(tester);
      await _tapPush(tester, _eventPush());
      app.router.go(AppRoutes.forum);
      await _settleTap(tester);
      expect(app.container.read(shownEventProvider), isNull);

      await _tapPush(tester, _eventPush());
      expect(_address(app.router), '/events/$_slug?date=$_saturday');
      expect(app.container.read(shownEventProvider)?.slug, _slug);
    });

    testWidgets('an event under a page inside the tabs is opened over it', (
      tester,
    ) async {
      final app = await _openApp(tester);
      await _tapPush(tester, _eventPush());
      await _tapPush(tester, _samplePayload);
      expect(find.byType(ForumThreadScreen), findsOneWidget);

      await _tapPush(tester, _eventPush());
      expect(app.container.read(shownEventProvider)?.slug, _slug);
      app.router.pop();
      await _settleTap(tester);
      expect(find.byType(ForumThreadScreen), findsOneWidget);
      await _close(tester, app);
    });

    testWidgets('pages over the tabs are closed for it, those inside stay', (
      tester,
    ) async {
      final app = await _openApp(tester);
      await _tapPush(tester, _samplePayload);
      for (var i = 0; i < 2; i++) {
        unawaited(app.router.push(AppRoutes.settings));
        await _settleTap(tester);
      }

      await _tapPush(tester, _eventPush());
      await _settleTap(tester);
      expect(tester.takeException(), isNull);
      expect(app.container.read(shownEventProvider)?.slug, _slug);

      app.router.pop();
      await _settleTap(tester);
      expect(find.byType(ForumThreadScreen), findsOneWidget);
      await _close(tester, app);
    });

    testWidgets('an event right under Settings is not opened twice', (
      tester,
    ) async {
      final app = await _openApp(tester);
      await _tapPush(tester, _eventPush());
      unawaited(app.router.push(AppRoutes.settings));
      await _settleTap(tester);

      await _tapPush(tester, _eventPush());
      await _settleTap(tester);
      expect(_eventPages(tester), hasLength(1));
      expect(app.container.read(shownEventProvider)?.slug, _slug);
    });

    testWidgets('with nothing under Settings, Home is', (tester) async {
      final app = await _openApp(tester);
      app.router.go(AppRoutes.settings);
      await _settleTap(tester);
      expect(find.byType(SettingsScreen), findsOneWidget);

      await _tapPush(tester, _eventPush());
      await _settleTap(tester);
      expect(app.container.read(shownEventProvider)?.slug, _slug);
      expect(app.told, isEmpty);
      app.router.pop();
      await _settleTap(tester);
      expect(find.byType(HomePage), findsOneWidget);
    });

    for (final (location, page) in [
      (AppRoutes.settings, SettingsScreen),
      (AppRoutes.careList, CareListScreen),
      ('/my-plants/$_saturday', PlantScreen),
    ]) {
      testWidgets('$page is closed for it', (tester) async {
        final app = await _openApp(tester, extra: _myPlantsOverrides());
        unawaited(app.router.push(location));
        await _settleTap(tester);
        expect(find.byType(page), findsOneWidget);

        await _tapPush(tester, _eventPush());
        await _settleTap(tester);
        expect(app.container.read(shownEventProvider)?.slug, _slug);
        expect(find.byType(page, skipOffstage: false), findsNothing);
        expect(app.told, isEmpty);
      });
    }

    testWidgets('the consent sheet is not touched, over Settings', (
      tester,
    ) async {
      final auth = FakeAuthService(
        loggedIn: false,
        initial: const AuthState(consentRequired: true),
      );
      final app = await _openApp(tester, authService: auth);
      unawaited(app.router.push(AppRoutes.settings));
      await _settleTap(tester);
      unawaited(showConsentSheet(rootNavigatorKey.currentContext!));
      await _settleTap(tester);

      await _tapPush(tester, _eventPush());
      await _settleTap(tester);
      expect(auth.declineTermsCalls, 0);
      expect(find.byType(ConsentSheet), findsOneWidget);
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.byType(EventScreen, skipOffstage: false), findsNothing);
      expect(app.told, isEmpty);
    });

    testWidgets('nor over a tab, where nothing opens under it', (tester) async {
      final auth = FakeAuthService(
        loggedIn: false,
        initial: const AuthState(consentRequired: true),
      );
      final app = await _openApp(tester, authService: auth);
      unawaited(showConsentSheet(rootNavigatorKey.currentContext!));
      await _settleTap(tester);

      await _tapPush(tester, _eventPush());
      expect(auth.declineTermsCalls, 0);
      expect(find.byType(ConsentSheet), findsOneWidget);
      expect(find.byType(EventScreen, skipOffstage: false), findsNothing);
      expect(app.told, isEmpty);
    });

    testWidgets('an event push never closes a profile being edited', (
      tester,
    ) async {
      final app = await _openApp(
        tester,
        extra: [
          userProfileServiceProvider.overrideWith(
            () => FakeUserProfileService(username: 'amy'),
          ),
        ],
      );
      // An allowed page above it is not closed either.
      for (final above in [null, AppRoutes.settings]) {
        if (above == null) {
          unawaited(app.router.push(AppRoutes.editProfile));
          await _settleTap(tester);
          await tester.enterText(find.byType(TextField), 'I grow ferns');
        } else {
          unawaited(app.router.push(above));
          await _settleTap(tester);
        }
        await _tapPush(tester, _eventPush());
        await _settleTap(tester);
        expect(_address(app.router), above ?? AppRoutes.editProfile);
        expect(find.byType(EventScreen, skipOffstage: false), findsNothing);
      }
      expect(app.told, [_finishFirst, _finishFirst]);

      app.router.pop();
      await _settleTap(tester);
      expect(find.byType(EditProfileScreen), findsOneWidget);
      expect(find.text('I grow ferns'), findsOneWidget);
    });

    testWidgets('a dialog over Settings, and one under it, stay', (
      tester,
    ) async {
      final app = await _openApp(tester);
      unawaited(app.router.push(AppRoutes.settings));
      await _settleTap(tester);
      unawaited(
        showDialog<void>(
          context: rootNavigatorKey.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Half-written')),
        ),
      );
      await _settleTap(tester);
      for (final isUnder in [false, true]) {
        if (isUnder) {
          unawaited(app.router.push(AppRoutes.settings));
          await _settleTap(tester);
        }
        await _tapPush(tester, _eventPush());
        await _settleTap(tester);
        expect(find.text('Half-written', skipOffstage: false), findsOneWidget);
        expect(
          find.byType(SettingsScreen, skipOffstage: false),
          findsNWidgets(isUnder ? 2 : 1),
        );
        expect(find.byType(EventScreen, skipOffstage: false), findsNothing);
      }
      expect(app.told, [_finishFirst, _finishFirst]);
    });

    testWidgets('a dialog over a tab stays, and the event opens under it', (
      tester,
    ) async {
      final app = await _openApp(tester);
      unawaited(
        showDialog<void>(
          context: rootNavigatorKey.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Half-written')),
        ),
      );
      await _settleTap(tester);
      await _tapPush(tester, _eventPush());
      expect(find.text('Half-written'), findsOneWidget);
      expect(_eventPages(tester), hasLength(1));
      expect(app.told, isEmpty);
    });

    testWidgets('a page that will not close stays, and those above it', (
      tester,
    ) async {
      final app = await _openApp(tester, extra: _myPlantsOverrides());
      var refusals = 0;
      unawaited(app.router.push(AppRoutes.settings));
      await _settleTap(tester);
      final entry = _Refusal(() => refusals++);
      final settings = ModalRoute.of(
        tester.element(find.byType(SettingsScreen)),
      )!..registerPopEntry(entry);
      unawaited(app.router.push(AppRoutes.careList));
      await _settleTap(tester);

      await _tapPush(tester, _eventPush());
      await _settleTap(tester);
      expect(find.byType(CareListScreen), findsOneWidget);
      expect(settings.isActive, isTrue);
      expect(refusals, 0);
      expect(find.byType(EventScreen, skipOffstage: false), findsNothing);
      expect(app.told, [_finishFirst]);
      settings.unregisterPopEntry(entry);
    });

    testWidgets('three taps for a date that is gone give one page', (
      tester,
    ) async {
      final app = await _openApp(tester);
      const gone = '6f1c2d3e-0000-4000-8000-0000000000ff';
      for (var i = 0; i < 3; i++) {
        await _tapPush(tester, _eventPush(date: gone));
      }
      expect(_eventPages(tester), hasLength(1));

      // Another date chosen there is another matter.
      await tester.ensureVisible(find.textContaining('Jan 9').last);
      await tester.pump();
      await tester.tap(find.textContaining('Jan 9').last);
      await _settleTap(tester);
      expect(app.container.read(shownEventProvider)?.date, _nextSaturday);
      await _tapPush(tester, _eventPush(date: gone));
      expect(_eventPages(tester), hasLength(2));
    });

    testWidgets('three taps for an event that is gone give one page', (
      tester,
    ) async {
      await _openApp(tester, events: FakeEventsApi());
      for (var i = 0; i < 3; i++) {
        await _tapPush(tester, _eventPush());
      }
      expect(_eventPages(tester), hasLength(1));
      expect(find.text('Event not found'), findsOneWidget);
    });

    testWidgets('it can be opened again after leaving it', (tester) async {
      final app = await _openApp(tester);
      for (var i = 0; i < 2; i++) {
        await _tapPush(tester, _eventPush());
        expect(find.byType(EventScreen), findsOneWidget);
        app.router.pop();
        await _settleTap(tester);
        expect(find.byType(EventScreen), findsNothing);
      }
    });

    testWidgets('a_bad_address_does_nothing', (tester) async {
      final app = await _openApp(tester);
      var navigations = 0;
      void count() => navigations++;
      app.router.routerDelegate.addListener(count);
      addTearDown(() => app.router.routerDelegate.removeListener(count));

      for (final slug in [
        '../x',
        '',
        'a' * 121,
        null,
        7,
        'a b',
        'a/b',
        'a?date=b',
        'a%2Fb',
        'swap\n',
        'é',
      ]) {
        await _tapPush(tester, _eventPush(slug: slug));
      }

      expect(navigations, 0);
      expect(find.byType(HomePage), findsOneWidget);
    });

    testWidgets('an address of 120 characters, in any case, is passed on as '
        'given', (tester) async {
      final app = await _openApp(tester);
      final slug = 'Ab_-${'9' * 116}';
      await _tapPush(tester, _eventPush(slug: slug, date: null));
      expect(_askedFor(app), [slug, null]);
    });

    testWidgets('a_bad_date_is_left_out', (tester) async {
      final app = await _openApp(tester);
      for (final date in ['', 'tomorrow', '$_saturday&x=1', '2027-01-02']) {
        await _tapPush(tester, _eventPush(date: date));
        expect(_askedFor(app), [_slug, null], reason: date);
        expect(find.byType(EventScreen), findsOneWidget);
        app.router.pop();
        await _settleTap(tester);
      }
    });

    testWidgets('a topic id beside it does not make it a forum push', (
      tester,
    ) async {
      final app = await _openApp(tester);
      await _tapPush(
        tester,
        RemoteMessage(data: {..._eventPush().data, 'topic_id': '42'}),
      );
      await _tapPush(
        tester,
        RemoteMessage(
          data: {
            ..._eventPush(slug: '../x').data,
            'topic_id': '42',
          },
        ),
      );
      expect(find.byType(ForumThreadScreen), findsNothing);
      expect(_address(app.router), '/events/$_slug?date=$_saturday');
    });

    testWidgets('detached while waiting for the session it opens nothing', (
      tester,
    ) async {
      final container = _restoringCareContainer(extra: _eventOverrides());
      addTearDown(container.dispose);
      final router = await _pumpRouter(tester, container);
      final service = _TestablePushMessageRouterService(
        () => router,
        _FakeMessaging(initialMessage: _eventPush()),
        awaitAuthRestore: container.read(authRestoreWaiterProvider),
        isEventInView: container.read(shownEventProvider.notifier).isShowing,
      );
      await _settleTap(tester);
      service.detach();
      (container.read(authServiceProvider.notifier) as _RestoringAuthService)
          .finishRestore();
      await _drainSplashTimer(tester);
      expect(find.byType(EventScreen), findsNothing);
    });
  });

  group('a tapped event notice shows the change', () {
    const down = EventFailure(FailureKind.refused, 'Down.');

    CursorPage<DateCard> listOf({required bool cancelled}) => CursorPage(
      items: [
        aMockCard(
          _saturday,
          slug: _slug,
          title: 'Riverside Farmers Market',
          start: '2027-01-02T09:00',
          end: '2027-01-02T15:00',
          cancelled: cancelled,
        ),
      ],
    );

    late FakeEventsApi api;
    setUp(() {
      api = FakeEventsApi()
        ..detailResult = _market()
        ..listResult = listOf(cancelled: false);
    });

    void cancel() => api
      ..detailResult = _market(cancelled: true)
      ..listResult = listOf(cancelled: true);

    List<Object?> datesAsked() => [
      for (final call in api.callsTo('detail')) call.args.last,
    ];

    testWidgets('on the page left open in the background', (tester) async {
      final app = await _openApp(tester, events: api);
      await _tapPush(tester, _eventPush());
      expect(find.text('Will you be there?'), findsOneWidget);
      expect(api.callsTo('attendees'), hasLength(1));

      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      cancel();
      final gate = api.hold('detail');
      await _tapPush(tester, _eventPush());
      // What was there stays until the answer.
      expect(find.text('Will you be there?'), findsOneWidget);
      gate.complete();
      await _settleTap(tester);

      expect(find.text('This date is cancelled'), findsOneWidget);
      expect(datesAsked(), [_saturday, _saturday]);
      expect(api.callsTo('attendees').map((call) => call.args), [
        [_slug, _saturday, null],
        [_slug, _saturday, null],
      ]);
      expect(_eventPages(tester), hasLength(1));
      expect(_address(app.router), '/events/$_slug?date=$_saturday');
    });

    testWidgets('at the date on the page, when it names none', (tester) async {
      final app = await _openApp(tester, events: api);
      await _tapPush(tester, _eventPush(date: _nextSaturday));
      cancel();
      await _tapPush(tester, _eventPush(date: null));
      expect(datesAsked(), [_nextSaturday, _nextSaturday]);
      expect(app.container.read(shownEventProvider)?.date, _nextSaturday);
    });

    testWidgets('on a page opened over one of the same event', (tester) async {
      final app = await _openApp(tester, events: api);
      await _tapPush(tester, _eventPush());
      await _tapPush(tester, _samplePayload);
      expect(find.byType(ForumThreadScreen), findsOneWidget);
      cancel();

      await _tapPush(tester, _eventPush());
      expect(find.text('This date is cancelled'), findsOneWidget);
      expect(datesAsked(), [_saturday, _saturday]);
      expect(api.callsTo('attendees'), hasLength(2));

      app.router.pop();
      await _settleTap(tester);
      app.router.pop();
      await _settleTap(tester);
      expect(find.text('This date is cancelled'), findsOneWidget);
      expect(datesAsked(), hasLength(2));
      await _close(tester, app);
    });

    testWidgets('asking once for a date that the event does not list', (
      tester,
    ) async {
      const later = '6f1c2d3e-0000-4000-8000-0000000000cc';
      final app = await _openApp(tester, events: api);
      await _tapPush(tester, _eventPush());
      api.detailResult = aMockEvent(
        slug: _slug,
        upcoming: [
          ..._market().upcomingDates,
          aMockDate(
            later,
            start: '2028-01-08T09:00',
            end: '2028-01-08T15:00',
            cancelled: true,
          ),
        ],
      );
      final gate = api.hold('detail');
      await _tapPush(tester, _eventPush(date: later));
      gate.complete();
      await _settleTap(tester);

      expect(datesAsked(), [_saturday, later]);
      expect(app.container.read(shownEventProvider)?.date, later);
      expect(find.text('This date is cancelled'), findsOneWidget);

      app.router.pop();
      await _settleTap(tester);
      expect(app.container.read(shownEventProvider)?.date, _saturday);
    });

    testWidgets('on the list after Back', (tester) async {
      final app = await _openApp(tester, events: api);
      app.router.go(AppRoutes.events);
      await _settleTap(tester);
      expect(find.byType(EventsScreen), findsOneWidget);
      expect(find.text('Cancelled'), findsNothing);
      cancel();

      await _tapPush(tester, _eventPush());
      app.router.pop();
      await _settleTap(tester);
      expect(find.byType(EventsScreen), findsOneWidget);
      expect(find.text('Cancelled'), findsOneWidget);
      expect(api.callsTo('list'), hasLength(2));
      expect(api.callsTo('detail'), hasLength(1));
    });

    testWidgets('and if it cannot be read, the page stays without a word', (
      tester,
    ) async {
      final app = await _openApp(tester, events: api);
      app.router.go(AppRoutes.events);
      await _settleTap(tester);
      await _tapPush(tester, _eventPush());
      for (final method in ['detail', 'attendees', 'list']) {
        api.failures[method] = down;
      }
      await _tapPush(tester, _eventPush());

      for (final method in ['detail', 'attendees', 'list']) {
        expect(api.callsTo(method).length, greaterThan(1), reason: method);
      }
      expect(find.text('Will you be there?'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(app.told, isEmpty);
    });

    testWidgets('later, when unsaved work keeps it from opening', (
      tester,
    ) async {
      final app = await _openApp(
        tester,
        events: api,
        extra: [
          userProfileServiceProvider.overrideWith(
            () => FakeUserProfileService(username: 'amy'),
          ),
        ],
      );
      await _tapPush(tester, _eventPush());
      unawaited(app.router.push(AppRoutes.editProfile));
      await _settleTap(tester);
      cancel();
      await _tapPush(tester, _eventPush());
      expect(app.told, [_finishFirst]);
      expect(datesAsked(), [_saturday, _saturday]);

      app.router.pop();
      await _settleTap(tester);
      expect(find.text('This date is cancelled'), findsOneWidget);
      expect(datesAsked(), hasLength(2));
    });

    testWidgets('right under Settings, with one request', (tester) async {
      final app = await _openApp(tester, events: api);
      await _tapPush(tester, _eventPush());
      unawaited(app.router.push(AppRoutes.settings));
      await _settleTap(tester);
      cancel();
      await _tapPush(tester, _eventPush());
      await _settleTap(tester);
      expect(find.text('This date is cancelled'), findsOneWidget);
      expect(datesAsked(), [_saturday, _saturday]);
    });

    testWidgets('a launch reads it once, after the session is back', (
      tester,
    ) async {
      final app = await _startEvents(
        tester,
        initial: _eventPush(id: 'tap-1'),
        events: api,
        isRestoring: true,
      );
      await _settleTap(tester);
      expect(api.calls, isEmpty);
      for (final user in ['user-1', null]) {
        expect(
          app.container.read(eventDetailProvider(_slug, user).exists),
          isFalse,
        );
      }
      (app.container.read(authServiceProvider.notifier)
              as _RestoringAuthService)
          .finishRestore();
      await _settleTap(tester);
      await _drainSplashTimer(tester);
      expect(find.byType(EventScreen), findsOneWidget);
      // The message that launched the app comes as an opened one too.
      await _tapPush(tester, _eventPush(id: 'tap-1'));
      expect(api.callsTo('detail'), hasLength(1));
      expect(api.callsTo('attendees'), hasLength(1));

      await _tapPush(tester, _eventPush(id: 'tap-2'));
      expect(api.callsTo('detail'), hasLength(2));
    });

    testWidgets('nothing is read or made where no page has events', (
      tester,
    ) async {
      final app = await _openApp(tester, events: api);
      app.container.read(refreshEventProvider)((slug: _slug, date: _saturday));
      await _settleTap(tester);
      expect(api.calls, isEmpty);
      expect(app.container.read(eventsFilterProvider.exists), isFalse);
      expect(
        app.container.read(eventDetailProvider(_slug, '').exists),
        isFalse,
      );
    });

    testWidgets('a bad address reads nothing', (tester) async {
      final app = await _openApp(tester, events: api);
      app.router.go(AppRoutes.events);
      await _settleTap(tester);
      await _tapPush(tester, _eventPush());
      api.calls.clear();
      await _tapPush(tester, _eventPush(slug: '../x'));
      await _tapPush(tester, _eventPush(slug: null));
      expect(api.calls, isEmpty);
    });
  });
}
