import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:plant_community_mobile/features/blog/models/blog_post.dart';
import 'package:plant_community_mobile/features/blog/services/blog_api.dart';
import 'package:plant_community_mobile/features/forum/models/forum_home.dart';
import 'package:plant_community_mobile/features/forum/models/forum_topic.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/home/home_keys.dart';
import 'package:plant_community_mobile/features/home/home_page.dart';
import 'package:plant_community_mobile/features/home/home_providers.dart';
import 'package:plant_community_mobile/features/home/widgets/check_row.dart';
import 'package:plant_community_mobile/features/home/widgets/due_pager.dart';
import 'package:plant_community_mobile/features/home/widgets/health_card.dart';
import 'package:plant_community_mobile/features/home/widgets/home_header.dart';
import 'package:plant_community_mobile/features/home/widgets/home_headline.dart';
import 'package:plant_community_mobile/features/home/widgets/home_skeleton.dart';
import 'package:plant_community_mobile/features/home/widgets/new_user_card.dart';
import 'package:plant_community_mobile/features/home/widgets/next_up_card.dart';
import 'package:plant_community_mobile/features/home/widgets/reading_section.dart';
import 'package:plant_community_mobile/features/home/widgets/week_list.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_mirror.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/onboarding/onboarding_checklist_card.dart';
import 'package:plant_community_mobile/features/onboarding/onboarding_checklist_service.dart';
import 'package:plant_community_mobile/features/scan/capture_session.dart';
import 'package:plant_community_mobile/features/scan/capture_steps.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/features/scan/scan_job_tracker.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';
import 'package:plant_community_mobile/shared/widgets/canopy_surfaces.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';

import '../my_plants/support/my_plants_test_support.dart'
    show FlushApi, mirrorDoc;
import 'support/home_test_support.dart';

ScanAllowance _allowance({
  bool isPremium = false,
  int remaining = 1,
  int premiumLimit = 3,
}) => ScanAllowance(
  isPremium: isPremium,
  diagnoseRemaining: remaining,
  diagnoseLimit: isPremium ? premiumLimit : 1,
  identifyRemaining: 5,
  identifyLimit: 5,
  resetsAt: DateTime.utc(2026, 11, 3),
  plantIdAvailable: true,
  slowAfterSeconds: 45,
  premiumDiagnoseLimit: premiumLimit,
);

/// The server side of one scan: the allowance drops when a job is created
/// and comes back when it is cancelled.
class _ScanServer extends ScanJobApi {
  _ScanServer() : super(ApiService(baseUrl: 'https://api.test'));

  int remaining = 1;
  ScanJobStatus next = ScanJobStatus.processing;

  ScanJob _job(ScanJobStatus status) => ScanJob(
    id: 'job-1',
    mode: ScanMode.diagnose,
    status: status,
    chargedAs: 'diagnose',
    result: null,
    photos: const {},
    coverPhoto: null,
    createdAt: DateTime.utc(2026, 11, 2, 9, 30),
  );

  @override
  Future<ScanAllowance> allowance() async => _allowance(remaining: remaining);

  @override
  Future<ScanJob> create(
    CaptureResult r, {
    String? retryOf,
    String? plantUuid,
    void Function(double)? onProgress,
  }) async {
    remaining = 0;
    return _job(ScanJobStatus.pending);
  }

  @override
  Future<ScanJob> get(String id) async => _job(next);

  @override
  Future<ScanJob> cancel(String id) async {
    remaining = 1;
    return _job(ScanJobStatus.cancelled);
  }
}

const _capture = CaptureResult(
  mode: ScanMode.diagnose,
  shots: {CaptureRole.problem: '/tmp/p.jpg'},
);

/// HomePage over the REAL tracker, so the allowance line sees what the
/// tracker does.
Future<(_ScanServer, ProviderContainer)> _pumpWithTracker(
  WidgetTester tester,
) async {
  FlutterSecureStorage.setMockInitialValues({});
  final server = _ScanServer();
  final container = ProviderContainer(
    overrides: [
      scanJobApiProvider.overrideWithValue(server),
      scanTrackerStorageProvider.overrideWithValue(
        const FlutterSecureStorage(),
      ),
      currentUserIdProvider.overrideWithValue('user-1'),
      firebaseFirestoreProvider.overrideWithValue(FakeFirebaseFirestore()),
      homeDisplayNameProvider.overrideWithValue(null),
      homeLatestPostProvider.overrideWith((ref) async => null),
      homeThreadProvider.overrideWith((ref) async => null),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.build(Brightness.light, AppDensity.cozy),
        home: const HomePage(),
      ),
    ),
  );
  // The (empty) plants snapshot arrives, then the new-user screen fades in.
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return (server, container);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 1));
  await tester.pump();
}

const _newUserTitle = "Let's meet your first plant.";
final _now = DateTime(2026, 12, 19, 10);
DateTime _inDays(int n) => DateTime(2026, 12, 19 + n, 17);

final _monstera = plant(
  'm',
  common: 'Monstera',
  latin: 'Monstera deliciosa',
  wateringDays: 9,
  tasks: [water(_inDays(0))],
);
final _queen = plant(
  'q',
  common: 'Marble Queen',
  status: 'diseased',
  source: 'scan',
  summary: 'Leaf spot on two leaves',
);
final _fig = plant('f', common: 'Fiddle-leaf fig', tasks: [water(_inDays(3))]);

const _post = BlogPostSummary(id: 7, slug: 'winter', title: 'Winter watering');
const _thread = ForumRecentTopic(
  id: 31,
  slug: 'yellow',
  title: 'Yellow leaves?',
  board: ForumTopicBoardRef(id: 2, slug: 'help', title: 'Plant help'),
  replyCount: 3,
);

class _CountingBlogApi implements BlogApi {
  int fetches = 0;

  @override
  Future<BlogPostPage> fetchPosts({String? tag, int offset = 0}) async {
    fetches++;
    return const BlogPostPage(items: [_post], totalCount: 1);
  }

  @override
  String mediaUrl(String url) => url;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Uid extends Notifier<String?> {
  @override
  String? build() => 'u1';
  void set(String? uid) => state = uid;
}

final _uid = NotifierProvider<_Uid, String?>(_Uid.new);

class _NoChecklist extends OnboardingChecklistService {
  @override
  Future<OnboardingChecklist?> build() async => null;
}

void main() {
  group('allowance line follows the scan job', () {
    testWidgets('the home line updates after a job finishes', (tester) async {
      final (server, container) = await _pumpWithTracker(tester);
      expect(find.text('1 check left today'), findsOneWidget);
      final tracker = container.read(scanJobTrackerProvider.notifier);
      await tracker.restored;

      await tracker.submit(_capture);
      await _settle(tester);
      expect(find.text('No checks left today · Go premium for 3'), findsOne);

      // The health check never ran: the server refunds the check.
      server
        ..remaining = 1
        ..next = ScanJobStatus.degraded;
      await tester.pump(scanJobPollInterval);
      await _settle(tester);
      expect(container.read(scanJobTrackerProvider).phase, TrackerPhase.ready);
      expect(find.text('1 check left today'), findsOneWidget);
      tracker.dismiss();
      await _settle(tester);
    });

    testWidgets('the home line updates after a cancel', (tester) async {
      final (_, container) = await _pumpWithTracker(tester);
      final tracker = container.read(scanJobTrackerProvider.notifier);
      await tracker.restored;
      await tracker.submit(_capture);
      await _settle(tester);
      expect(find.text('No checks left today · Go premium for 3'), findsOne);

      await tracker.cancel();
      await _settle(tester);
      expect(find.text('1 check left today'), findsOneWidget);
    });
  });

  group('which screen', () {
    testWidgets('signed out: new-user screen, no checklist', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(wrapHome(const HomePage(), uid: null));
      await tester.pump();
      expect(find.text(_newUserTitle), findsOneWidget);
      expect(
        find.text(
          "Take one photo. We'll name it, check its health and set up its "
          'care.',
        ),
        findsOneWidget,
      );
      expect(find.byType(NewUserCard), findsOneWidget);
      expect(find.byType(OnboardingChecklistCard), findsNothing);
      expect(find.byType(ReadingSection), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
    });

    testWidgets('signed in, no plants: new-user screen with checklist', (
      tester,
    ) async {
      setPhone(tester);
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(
        wrapHome(const HomePage(), view: viewOf([], _now)),
      );
      await tester.pump();
      expect(find.text(_newUserTitle), findsOneWidget);
      expect(find.byType(OnboardingChecklistCard), findsOneWidget);
    });

    testWidgets('not loaded: skeleton, and no new-user headline', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        wrapHome(const HomePage(), view: viewOf([], _now, loaded: false)),
      );
      await tester.pump();
      expect(find.byType(HomeSkeleton), findsOneWidget);
      expect(find.byType(HomeHeader), findsOneWidget);
      expect(find.text(_newUserTitle), findsNothing);
      await tester.pump(const Duration(seconds: 10));
      expect(find.byType(HomeSkeleton), findsOneWidget);
    });

    testWidgets(
      'empty cached snapshot: skeleton, then new-user screen after 3 s',
      (tester) async {
        setPhone(tester);
        FlutterSecureStorage.setMockInitialValues({});
        await tester.pumpWidget(
          wrapHome(const HomePage(), view: viewOf([], _now, fromCache: true)),
        );
        await tester.pump();
        expect(find.byType(HomeSkeleton), findsOneWidget);
        expect(find.text(_newUserTitle), findsNothing);
        await tester.pump(const Duration(milliseconds: 2900));
        expect(find.text(_newUserTitle), findsNothing);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(find.text(_newUserTitle), findsOneWidget);
        expect(find.byType(HomeSkeleton), findsNothing);
      },
    );

    testWidgets('plants arriving within 3 s cancel the switch', (tester) async {
      setPhone(tester);
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(
        wrapHome(const HomePage(), view: viewOf([], _now, fromCache: true)),
      );
      await tester.pump(const Duration(seconds: 2));
      final view = containerOf(
        tester,
        find.byType(HomePage),
      ).read(testViewProvider.notifier);
      // Still the cache talking: the server has not answered yet.
      view.set(viewOf([_monstera], _now, fromCache: true));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('Monstera needs you today.'), findsOneWidget);
      expect(find.text(_newUserTitle), findsNothing);

      // The cached plants go again before the server answers: the wait
      // starts over; it does not carry on from the first one.
      view.set(viewOf([], _now, fromCache: true));
      await tester.pump(const Duration(milliseconds: 2500));
      expect(find.byType(HomeSkeleton), findsOneWidget);
      expect(find.text(_newUserTitle), findsNothing);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text(_newUserTitle), findsOneWidget);
    });

    testWidgets("load error: Couldn't load your plants, Try again reloads", (
      tester,
    ) async {
      setPhone(tester);
      var mirrorBuilds = 0;
      await tester.pumpWidget(
        wrapHome(
          const HomePage(),
          view: viewOf([], _now, loaded: false, error: Exception('offline')),
          overrides: [
            myPlantsMirrorProvider('u1').overrideWith((ref) {
              mirrorBuilds++;
              return const Stream.empty();
            }),
          ],
        ),
      );
      await tester.pump();
      final container = containerOf(tester, find.byType(HomePage));
      final sub = container.listen(myPlantsMirrorProvider('u1'), (_, _) {});
      addTearDown(sub.close);
      expect(mirrorBuilds, 1);
      expect(find.text("Couldn't load your plants"), findsOneWidget);
      expect(find.byType(HomeSkeleton), findsNothing);
      expect(find.textContaining('offline'), findsNothing);
      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(mirrorBuilds, 2);
    });

    testWidgets('permission-denied: Verify your email to see your plants', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        wrapHome(
          const HomePage(),
          view: viewOf(
            [],
            _now,
            loaded: false,
            error: FirebaseException(plugin: 'x', code: 'permission-denied'),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Verify your email to see your plants'), findsOneWidget);
      expect(
        find.text('Open the link we emailed you, then finish signing in.'),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsNothing);
    });
  });

  group('plants not on screen yet', () {
    final states = {
      'loading': viewOf([], _now, loaded: false),
      'load error': viewOf(
        [],
        _now,
        loaded: false,
        error: Exception('offline'),
      ),
      'verify email': viewOf(
        [],
        _now,
        loaded: false,
        error: FirebaseException(plugin: 'x', code: 'permission-denied'),
      ),
    };
    for (final MapEntry(key: name, value: view) in states.entries) {
      testWidgets('$name: reading and the scan controls stay reachable', (
        tester,
      ) async {
        setPhone(tester);
        await tester.pumpWidget(
          wrapHome(const HomePage(), view: view, post: _post, thread: _thread),
        );
        await tester.pump();
        expect(
          find.byType(ReadingSection, skipOffstage: false),
          findsOneWidget,
        );
        expect(find.byType(CheckRow, skipOffstage: false), findsOneWidget);
        expect(
          find.byKey(HomePage.checkPlantKey, skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.byKey(HomePage.justIdentifyKey, skipOffstage: false),
          findsOneWidget,
        );
        expect(
          find.text('Winter watering', skipOffstage: false),
          findsOneWidget,
        );
      });
    }

    testWidgets(
      'a user the server said has no plants is not sent back to placeholders '
      'by a later cached snapshot',
      (tester) async {
        setPhone(tester);
        FlutterSecureStorage.setMockInitialValues({});
        await tester.pumpWidget(
          wrapHome(const HomePage(), view: viewOf([], _now)),
        );
        await tester.pumpAndSettle();
        expect(find.text(_newUserTitle), findsOneWidget);

        // Signal drops: Firestore re-emits the same empty list from cache.
        containerOf(tester, find.byType(HomePage))
            .read(testViewProvider.notifier)
            .set(viewOf([], _now, fromCache: true));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text(_newUserTitle), findsOneWidget);
        expect(find.byType(HomeSkeleton), findsNothing);
        await tester.pump(const Duration(seconds: 4));
      },
    );
  });

  testWidgets(
    'another account signing in on this phone waits for its own server answer',
    (tester) async {
      setPhone(tester);
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserIdProvider.overrideWith((ref) => ref.watch(_uid)),
            myPlantsViewProvider.overrideWith(
              (ref) => ref.watch(testViewProvider),
            ),
            myPlantsClockProvider.overrideWithValue(() => _now),
            homeDisplayNameProvider.overrideWithValue(null),
            homeLatestPostProvider.overrideWith((ref) async => null),
            homeThreadProvider.overrideWith((ref) async => null),
            scanAllowanceProvider.overrideWith((ref) async => null),
            onboardingChecklistServiceProvider.overrideWith(_NoChecklist.new),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light, AppDensity.cozy),
            home: const HomePage(),
          ),
        ),
      );
      final container = containerOf(tester, find.byType(HomePage));
      container.read(testViewProvider.notifier).set(viewOf([], _now));
      await tester.pumpAndSettle();
      expect(find.text(_newUserTitle), findsOneWidget);

      // The first account has no plants. The second one's first snapshot is
      // an empty cache read, which says nothing about its plants.
      container.read(_uid.notifier).set('u2');
      container
          .read(testViewProvider.notifier)
          .set(viewOf([], _now, fromCache: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(HomeSkeleton), findsOneWidget);
      expect(find.text(_newUserTitle), findsNothing);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    },
  );

  group('today', () {
    testWidgets('sections in order', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        wrapHome(
          HomePage(now: () => _now),
          view: viewOf([_monstera, _queen, _fig], _now),
          displayName: 'Sam Lee',
          post: _post,
          thread: _thread,
          allowance: allowanceOf(),
        ),
      );
      await tester.pump();
      expect(find.text('Monstera needs you today, Sam.'), findsOneWidget);
      final tops = [
        for (final type in [
          HomeHeader,
          HomeHeadline,
          DuePager,
          CheckRow,
          HealthCard,
          WeekList,
          ReadingSection,
        ])
          tester.getTopLeft(find.byType(type, skipOffstage: false)).dy,
      ];
      expect(tops, [...tops]..sort());
      expect(tops.toSet().length, tops.length);
      expect(find.byType(NewUserCard), findsNothing);
      expect(find.byType(OnboardingChecklistCard), findsNothing);
      expect(find.text('Winter watering', skipOffstage: false), findsOneWidget);
      expect(find.text('Yellow leaves?', skipOffstage: false), findsOneWidget);
      expect(find.text('1 check left today', skipOffstage: false), findsOne);
    });

    testWidgets('nothing due: the next-up hero, the rest in This week', (
      tester,
    ) async {
      setPhone(tester);
      final later = plant(
        'p',
        common: 'Pothos',
        tasks: [water(DateTime(2026, 12, 24, 17))],
      );
      await tester.pumpWidget(
        wrapHome(HomePage(now: () => _now), view: viewOf([_fig, later], _now)),
      );
      await tester.pump();
      expect(find.text('Nothing to do today.'), findsOneWidget);
      expect(find.text('Your 2 plants are on schedule.'), findsOneWidget);
      expect(find.byType(DuePager), findsNothing);
      // The hero shows the fig, so This week does not repeat it.
      expect(
        find.descendant(
          of: find.byType(NextUpCard),
          matching: find.text('Fiddle-leaf fig'),
        ),
        findsOneWidget,
      );
      final week = find.byType(WeekList, skipOffstage: false);
      expect(
        find.descendant(
          of: week,
          matching: find.text('Pothos', skipOffstage: false),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: week,
          matching: find.text('Fiddle-leaf fig', skipOffstage: false),
        ),
        findsNothing,
      );
      expect(
        // One hero card per plant now; the first is the soonest.
        tester.getTopLeft(find.byType(NextUpCard).first).dy,
        lessThan(tester.getTopLeft(find.byType(CheckRow)).dy),
      );
    });

    testWidgets('one upcoming task: the hero has it, no This week', (
      tester,
    ) async {
      setPhone(tester);
      await tester.pumpWidget(
        wrapHome(HomePage(now: () => _now), view: viewOf([_fig], _now)),
      );
      await tester.pump();
      expect(find.text('Your plant is on schedule.'), findsOneWidget);
      expect(find.byType(NextUpCard), findsOneWidget);
      expect(find.byType(WeekList, skipOffstage: false), findsNothing);
    });

    testWidgets('healthy plants: no HealthCard', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        wrapHome(const HomePage(), view: viewOf([_monstera], _now)),
      );
      await tester.pump();
      expect(find.byType(HealthCard, skipOffstage: false), findsNothing);
    });

    testWidgets('no upcoming: no WeekList', (tester) async {
      setPhone(tester);
      await tester.pumpWidget(
        wrapHome(const HomePage(), view: viewOf([_monstera], _now)),
      );
      await tester.pump();
      expect(find.byType(WeekList, skipOffstage: false), findsNothing);
      expect(find.text('This week', skipOffstage: false), findsNothing);
    });

    testWidgets('an absent section leaves no gap', (tester) async {
      setPhone(tester);
      double gapAboveReading() =>
          tester
              .getTopLeft(find.byType(ReadingSection, skipOffstage: false))
              .dy -
          tester.getBottomLeft(find.byType(CheckRow, skipOffstage: false)).dy;
      await tester.pumpWidget(
        wrapHome(
          const HomePage(),
          view: viewOf([plant('p', common: 'P')], _now),
        ),
      );
      await tester.pump();
      final ext = AppTheme.build(
        Brightness.light,
        AppDensity.cozy,
      ).extension<GreenThumbExtension>()!;
      expect(gapAboveReading(), ext.gapY * 3);
    });

    testWidgets('a server rejection shows a snack bar', (tester) async {
      setPhone(tester);
      final outbox = RecordingOutbox();
      await tester.pumpWidget(
        wrapHome(
          const HomePage(),
          view: MyPlantsView(
            plants: [_monstera],
            loaded: true,
            rejections: const [
              RejectionNotice(
                actionId: 'a1',
                type: 'log_care',
                reason: 'plant_gone',
              ),
            ],
          ),
          overrides: [myPlantsOutboxProvider.overrideWithValue(outbox)],
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.text("That plant was removed, so the change wasn't saved."),
        findsOneWidget,
      );
      expect(outbox.dismissed, ['a1']);
    });

    for (final brightness in Brightness.values) {
      testWidgets(
        '${brightness.name} theme holds at 375 wide, text scale 1.5',
        (tester) async {
          setPhone(tester, width: 375, height: 812);
          const long = "Zamioculcas zamiifolia 'Raven' variegata longname";
          final plants = [
            plant(
              'z',
              latin: long,
              wateringDays: 14,
              status: 'pest_damage',
              source: 'scan',
              summary:
                  'Webbing under the leaves and pale stippling on top: '
                  'likely spider mites.',
              tasks: [water(_inDays(-12)), feed(_inDays(0))],
            ),
            plant('y', latin: long, tasks: [water(_inDays(2))]),
            _queen,
          ];
          await tester.pumpWidget(
            wrapHome(
              HomePage(now: () => _now),
              view: viewOf(plants, _now),
              displayName: 'Bartholomew',
              post: _post,
              thread: _thread,
              allowance: allowanceOf(remaining: 0),
              brightness: brightness,
              textScale: 1.5,
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          await tester.drag(
            find.byType(SingleChildScrollView),
            const Offset(0, -3000),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('the user\'s own data', () {
    testWidgets('Watered takes the card away and Undo brings it back', (
      tester,
    ) async {
      setPhone(tester);
      final clock = DateTime.utc(2026, 12, 18, 16);
      final firestore = FakeFirebaseFirestore();
      await firestore
          .collection('users')
          .doc('user-1')
          .collection('my_plants')
          .doc('m1')
          .set(
            mirrorDoc(
              uuid: 'm1',
              nextTasks: [
                {
                  'task_type': 'watering',
                  'scheduled_date': '2026-12-18T15:00:00+00:00',
                },
              ],
            ),
          );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            firebaseFirestoreProvider.overrideWithValue(firestore),
            currentUserIdProvider.overrideWithValue('user-1'),
            apiServiceProvider.overrideWithValue(FlushApi()),
            myPlantsClockProvider.overrideWithValue(() => clock),
            homeDisplayNameProvider.overrideWithValue(null),
            homeLatestPostProvider.overrideWith((ref) async => null),
            homeThreadProvider.overrideWith((ref) async => null),
            scanAllowanceProvider.overrideWith((ref) async => null),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light, AppDensity.cozy),
            home: HomePage(now: () => clock),
          ),
        ),
      );
      await _settle(tester);
      await tester.pumpAndSettle();
      expect(find.text('Monstera needs you today.'), findsOneWidget);
      expect(find.byType(DuePager), findsOneWidget);

      await tester.tap(find.text('Mark watered'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Nothing to do today.'), findsOneWidget);
      expect(find.byType(DuePager), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Monstera needs you today.'), findsOneWidget);
      expect(find.byType(DuePager), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  });

  group('reading refresh', () {
    Future<(_CountingBlogApi, int Function())> pumpReal(
      WidgetTester tester,
    ) async {
      setPhone(tester);
      final api = _CountingBlogApi();
      var topicBuilds = 0;
      await tester.pumpWidget(
        wrapHome(
          const HomePage(),
          view: viewOf([_monstera], _now),
          realReading: true,
          overrides: [
            blogApiProvider.overrideWithValue(api),
            forumViewerProvider.overrideWithValue(null),
            homeRecentTopicsProvider(null).overrideWith((ref) async {
              topicBuilds++;
              return const [_thread];
            }),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Winter watering', skipOffstage: false), findsOneWidget);
      expect(find.text('Yellow leaves?', skipOffstage: false), findsOneWidget);
      expect(api.fetches, 1);
      expect(topicBuilds, 1);
      return (api, () => topicBuilds);
    }

    testWidgets('pull to refresh fetches the post and thread again', (
      tester,
    ) async {
      final (api, topicBuilds) = await pumpReal(tester);
      await tester.drag(find.byType(HomeHeadline), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(api.fetches, 2);
      expect(topicBuilds(), 2);
      // The cards stay up while they reload.
      expect(find.text('Winter watering', skipOffstage: false), findsOneWidget);
    });

    testWidgets('app resume fetches the post and thread again', (tester) async {
      final (api, topicBuilds) = await pumpReal(tester);
      backgroundAndResume(tester);
      await tester.pumpAndSettle();
      expect(api.fetches, 2);
      expect(topicBuilds(), 2);
    });
  });

  testWidgets('the two scan controls keep their keys', (tester) async {
    expect(HomePage.checkPlantKey, homeCheckPlantKey);
    expect(HomePage.justIdentifyKey, homeJustIdentifyKey);
    setPhone(tester);
    await tester.pumpWidget(wrapHome(const HomePage(), uid: null));
    await tester.pump();
    expect(find.byKey(HomePage.checkPlantKey), findsOneWidget);
    expect(find.byKey(HomePage.justIdentifyKey), findsOneWidget);
  });

  testWidgets('CanopyGround fills the viewport, not the scrolled content', (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(
      wrapHome(
        const HomePage(),
        view: viewOf([_monstera, _queen, _fig], _now),
        post: _post,
        thread: _thread,
      ),
    );
    await tester.pump();
    expect(find.byType(CanopyGround), findsOneWidget);
    // The glow must be BEHIND the scroller, not inside it: a CanopyGround
    // under the scroll view is as tall as the content, so the glow would
    // stretch and scroll away.
    final groundHeight = tester.getSize(find.byType(CanopyGround)).height;
    final scroll = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    expect(groundHeight, lessThanOrEqualTo(852));
    expect(
      find.descendant(
        of: find.byWidget(scroll),
        matching: find.byType(CanopyGround),
      ),
      findsNothing,
    );
    final content = tester.getSize(
      find
          .descendant(
            of: find.byType(SingleChildScrollView),
            matching: find.byType(Column),
          )
          .first,
    );
    expect(content.height, greaterThan(852));
  });
}
