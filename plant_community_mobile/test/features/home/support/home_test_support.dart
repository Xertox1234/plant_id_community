import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/blog/models/blog_post.dart';
import 'package:plant_community_mobile/features/forum/models/forum_home.dart';
import 'package:plant_community_mobile/features/home/home_providers.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_outbox.dart';
import 'package:plant_community_mobile/features/my_plants/data/pending_actions.dart';
import 'package:plant_community_mobile/features/scan/scan_job_api.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';

/// A plant for Home's tests. [status] also gives the health label.
MyPlant plant(
  String uuid, {
  String common = '',
  String latin = '',
  String? photoUrl,
  String status = 'healthy',
  String source = 'default',
  String summary = '',
  DateTime? healthAt,
  int? wateringDays,
  List<NextTask> tasks = const [],
  List<PendingRescan> rescans = const [],
}) => MyPlant(
  uuid: uuid,
  commonName: common,
  scientificName: latin,
  photoUrl: photoUrl,
  health: MyPlantHealth(
    status: status,
    label: _labelOf(status),
    source: source,
    summary: summary,
    updatedAt: healthAt,
  ),
  nextTasks: tasks,
  care: CareSettings(wateringDays: wateringDays),
  pendingRescans: rescans,
);

String _labelOf(String status) {
  final words = status.replaceAll('_', ' ');
  return words.isEmpty ? '' : words[0].toUpperCase() + words.substring(1);
}

NextTask water(DateTime at) =>
    NextTask(taskType: 'watering', scheduledDate: at);

NextTask feed(DateTime at) =>
    NextTask(taskType: 'fertilizing', scheduledDate: at);

/// A view of [plants] with the day buckets `myPlantsView` builds: due today
/// or late in `dueToday`, 1 to 14 days ahead in `upcoming`, soonest first.
MyPlantsView viewOf(
  List<MyPlant> plants,
  DateTime now, {
  bool loaded = true,
  bool fromCache = false,
  Object? error,
}) {
  final dueToday = <DueCare>[];
  final upcoming = <DueCare>[];
  for (final p in plants) {
    for (final t in p.nextTasks) {
      final days = daysUntil(t.scheduledDate, now);
      if (days <= 0) {
        dueToday.add(DueCare(plant: p, task: t));
      } else if (days <= 14) {
        upcoming.add(DueCare(plant: p, task: t));
      }
    }
  }
  int byDue(DueCare a, DueCare b) =>
      a.task.scheduledDate.compareTo(b.task.scheduledDate);
  dueToday.sort(byDue);
  upcoming.sort(byDue);
  return MyPlantsView(
    plants: plants,
    dueToday: dueToday,
    upcoming: upcoming,
    loaded: loaded,
    isFromCache: fromCache,
    error: error,
  );
}

/// The view Home's tests show; `set` swaps it mid-test.
class TestView extends Notifier<MyPlantsView> {
  TestView(this._initial);
  final MyPlantsView _initial;

  @override
  MyPlantsView build() => _initial;

  void set(MyPlantsView view) => state = view;
}

final testViewProvider = NotifierProvider<TestView, MyPlantsView>(
  () => TestView(const MyPlantsView()),
);

/// A router that shows [child] at `/home` and records every other location
/// opened, with its `extra`.
class HomeNav {
  HomeNav();

  final visits = <(String, Object?)>[];
  late final GoRouter router;

  /// The last location opened, or `/home`.
  String get location => visits.isEmpty ? '/home' : visits.last.$1;
  Object? get extra => visits.isEmpty ? null : visits.last.$2;

  GoRoute _stub(String path, {String? name}) => GoRoute(
    path: path,
    name: name,
    builder: (_, state) {
      visits.add((state.uri.toString(), state.extra));
      return Scaffold(body: Text('at ${state.uri}'));
    },
  );

  void build(Widget child) {
    router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, _) => Scaffold(body: child),
        ),
        _stub('/profile'),
        _stub('/my-plants'),
        _stub('/my-plants/care'),
        _stub('/my-plants/:uuid'),
        _stub('/camera'),
        _stub('/care'),
        _stub('/blog'),
        _stub('/login'),
        _stub('/blog/:slug', name: 'blogPost'),
        _stub('/forum/topics/:id', name: 'forumTopic'),
      ],
    );
  }
}

/// [child] at `/home` under Home's providers. [bare] leaves the route
/// without a Scaffold, for a child that brings its own.
Widget wrapHome(
  Widget child, {
  String? uid = 'u1',
  MyPlantsView? view,
  String? displayName,
  BlogPostSummary? post,
  ForumRecentTopic? thread,
  ScanAllowance? allowance,
  DateTime Function()? now,
  Brightness brightness = Brightness.light,
  double textScale = 1,
  HomeNav? nav,
  bool realReading = false,
  List<Object> overrides = const [],
}) {
  final n = nav ?? HomeNav();
  n.build(child);
  return ProviderScope(
    overrides: [
      currentUserIdProvider.overrideWithValue(uid),
      apiServiceProvider.overrideWithValue(
        ApiService(baseUrl: 'https://api.test'),
      ),
      testViewProvider.overrideWith(
        () => TestView(view ?? const MyPlantsView()),
      ),
      myPlantsViewProvider.overrideWith((ref) => ref.watch(testViewProvider)),
      homeDisplayNameProvider.overrideWithValue(displayName),
      if (!realReading) ...[
        homeLatestPostProvider.overrideWith((ref) async => post),
        homeThreadProvider.overrideWith((ref) async => thread),
      ],
      scanAllowanceProvider.overrideWith((ref) async => allowance),
      myPlantsClockProvider.overrideWithValue(
        now ?? () => DateTime(2026, 12, 19, 10),
      ),
      ...overrides.cast(),
    ],
    child: MaterialApp.router(
      theme: AppTheme.build(brightness, AppDensity.cozy),
      routerConfig: n.router,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
    ),
  );
}

/// The [ProviderContainer] above [finder]'s widget.
ProviderContainer containerOf(WidgetTester tester, Finder finder) =>
    ProviderScope.containerOf(tester.element(finder));

/// Sizes the test surface as a phone, in logical pixels.
void setPhone(WidgetTester tester, {double width = 393, double height = 852}) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.reset);
}

/// WCAG contrast ratio of [a] on [b].
double contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

ScanAllowance allowanceOf({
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

/// An outbox that records what it is asked and sends nothing.
class RecordingOutbox implements MyPlantsOutbox {
  final sent = <PlantAction>[];
  final dismissed = <String>[];

  @override
  String send(PlantAction a, {Duration undoWindow = Duration.zero}) {
    sent.add(a);
    return 'action-${sent.length}';
  }

  @override
  bool undo(String actionId) => true;

  @override
  void dismissRejection(String actionId) => dismissed.add(actionId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The lifecycle events of the app leaving and coming back.
void backgroundAndResume(WidgetTester tester) {
  for (final s in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(s);
  }
}
