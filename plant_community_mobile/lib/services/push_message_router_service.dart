import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/routing/app_router.dart';
import '../core/routing/root_routes.dart';
import '../features/events/providers/refresh_event.dart';
import '../features/events/providers/shown_event.dart';
import '../features/my_plants/reminders/care_reminder_scheduler.dart';
import '../shared/root_scaffold_messenger.dart';
import 'auth_service.dart';

/// Registered via `FirebaseMessaging.onBackgroundMessage` in `main.dart`,
/// immediately after `Firebase.initializeApp()` succeeds and before
/// `runApp()`. The `vm:entry-point` pragma is required for Android AOT
/// builds — without it the release compiler tree-shakes the handler and it
/// is never invoked.
///
/// **This handler runs in a separate isolate**: no widget tree, no
/// `ProviderScope`, no `GoRouter` — it cannot navigate, and must never be
/// mistaken for a navigation hook. All it does is log, gated to debug
/// builds. Actual tap-to-navigate only ever happens inside
/// [PushMessageRouterService], via FCM's `onMessageOpenedApp` (warm resume)
/// or `getInitialMessage()` (cold start) — both of which only run on the
/// app's own isolate, after the user has tapped the notification and the
/// app has (re)launched into the foreground.
@pragma('vm:entry-point')
Future<void> pushBackgroundMessageHandler(RemoteMessage message) async {
  if (kDebugMode) {
    debugPrint('[PUSH] Background message received: ${message.data}');
  }
}

/// Routes a tapped push notification: a forum push to its topic (and
/// highlights the post, when the payload carries one) — todo 311; a care
/// reminder (`event: care_task_due`, sent by `garden_calendar`'s reminder
/// sweep, todo 410) to the plant it names, or to the Care list when it
/// covers several (My Plants slice 3); a tapped local care reminder
/// (payload `my-plants/{uuid}`) to its plant; and an event notice
/// (`type: event_notice`, sent by `events_host`) to its event. A topic and an
/// event open inside the tabs: a page over those is closed first, or, if it may
/// hold unsaved work, stays, and nothing opens ([_uncoverTabs]).
///
/// A sibling to `PushRegistrationService`, not an extension of it: token
/// registration is scoped to login/logout, tap-routing is scoped to the
/// app's whole lifetime, and the two lifecycles don't belong in the same
/// file.
///
/// FCM exposes exactly two tap entry points, both wired here:
/// - **Cold start** — the app was launched BY the tap (it wasn't already
///   running). [FirebaseMessaging.getInitialMessage] returns the message
///   that launched it; checked once, right after construction.
/// - **Warm resume** — the app was already running (foreground or
///   background) and the tap brought it forward.
///   [FirebaseMessaging.onMessageOpenedApp] fires the message.
///
/// ### The splash-screen race (cold start only — real bug, fixed here)
/// `SplashScreen` unconditionally calls `context.go(AppRoutes.home)` ~1.8s
/// after mount: a periodic progress timer ticks up to 100, cancels itself,
/// then chains a further `Future.delayed(300ms, () { if (mounted)
/// context.go(AppRoutes.home); })`. A cold-start push that resolves before
/// that delayed callback fires would otherwise get silently wiped out when
/// splash reroutes to `/home` out from under it. The fix: on cold start
/// ONLY, this service calls `router.go(AppRoutes.home)` immediately before
/// `router.pushNamed('forumTopic', ...)`. That either pre-empts splash's own
/// `go(home)` — splash's `dispose()` runs before its chained
/// `Future.delayed` callback fires, so that callback's own `if (mounted)`
/// guard (not the periodic timer's separate `if (!mounted) { timer.cancel();
/// return; }` guard, which only ever gates the timer's tick loop) makes the
/// call a no-op — or is a harmless no-op here if splash's `go(home)` already
/// ran first. Splash stays mounted through its exit transition after this
/// `go(home)` removes its route, so `mounted` alone did not close the race:
/// a restore that settled ~1.5–1.8 s after launch (the normal case for a
/// signed-in user) let splash's delayed redirect wipe the pushed page (owner
/// report 2026-12-20). Splash therefore redirects only while its route is
/// still current (`ModalRoute.isCurrent`), which this `go(home)` ends; the
/// restore-settle-time sweeps in `push_message_router_service_test.dart`
/// cover the window for the local, FCM and scan cold starts. This step is
/// deliberately **not** applied on warm resume — the user could be anywhere
/// in the app, and forcing a detour through home would discard whatever
/// screen they were on.
class PushMessageRouterService {
  PushMessageRouterService(
    this.routerAccessor, {
    this.awaitAuthRestore,
    this.isEventInView,
    this.refreshEvent,
    this.isConsentRequired,
    this.tell,
    Stream<String?>? localTaps,
    String? localLaunchPayload,
  }) {
    _openedAppSubscription = FirebaseMessaging.onMessageOpenedApp.listen(
      (message) => _route(message, isColdStart: false),
    );
    _localTapSubscription = localTaps?.listen(
      (payload) => routeLocalNotification(payload, isColdStart: false),
    );
    unawaited(_checkInitialMessage());
    if (localLaunchPayload != null) {
      routeLocalNotification(localLaunchPayload, isColdStart: true);
    }
  }

  /// Reads the live router on every navigation rather than caching one at
  /// construction — `pushNamed`/`go` work from any `Ref`-holding service, no
  /// `BuildContext`/`navigatorKey` needed. Built by the provider factory as
  /// `() => ref.read(appRouterProvider)`.
  final GoRouter Function() routerAccessor;

  /// Completes once the launch-time session restore has settled (see
  /// [waitForAuthRestore]). A cold-start care tap awaits it before pushing
  /// a protected My Plants page: until the launch JWT exchange finishes,
  /// `isAuthenticated` is false, and the router's redirect would send a
  /// signed-in user to `/login` (then on to `/profile`) instead of the
  /// page. Null — no wait — for callers with no auth to restore.
  final Future<void> Function()? awaitAuthRestore;

  /// Whether an event's page is the one in view. Null for callers without one.
  final bool Function(EventOnScreen event)? isEventInView;

  /// Reads the event again where a page has it, and the list. Null for callers
  /// without them.
  final RefreshEvent? refreshEvent;

  /// Whether the sign-up consent is being asked for (`showConsentSheet`).
  final bool Function()? isConsentRequired;

  /// Tells the person something, on the app's root messenger.
  final void Function(String text)? tell;

  /// Test seam, mirroring `PushRegistrationService.messaging`: a lazy
  /// getter so constructing this service in a unit test never touches
  /// `Firebase.initializeApp()`; test subclasses override it with a fake.
  @visibleForTesting
  FirebaseMessaging get messaging => FirebaseMessaging.instance;

  StreamSubscription<RemoteMessage>? _openedAppSubscription;
  StreamSubscription<String?>? _localTapSubscription;

  /// Bumped by [detach]. [_checkInitialMessage] captures it at entry and
  /// aborts if it changed across the `getInitialMessage()` await — mirrors
  /// `PushRegistrationService._epoch`.
  int _epoch = 0;

  Future<void> _checkInitialMessage() async {
    final epoch = _epoch;
    try {
      final initial = await messaging.getInitialMessage();
      if (initial == null || epoch != _epoch) return;
      _route(initial, isColdStart: true);
    } catch (e) {
      // Required, not optional: test/widget_test.dart and
      // test/integration/plant_identification_flow_test.dart both pump
      // MyApp without Firebase.initializeApp() and without overriding this
      // service's provider — accessing `messaging` above throws
      // synchronously ("no default Firebase app"), and that throw must not
      // escape into an unhandled zone error.
      if (kDebugMode) {
        debugPrint('[PUSH] getInitialMessage check failed: $e');
      }
    }
  }

  /// Routes a tap on the in-app foreground banner (todo 621): the app is
  /// running, so it is a warm tap.
  void routeTap(RemoteMessage message) => _route(message, isColdStart: false);

  void _route(RemoteMessage message, {required bool isColdStart}) {
    // A finished scan job carries `job_id` and no `topic_id`.
    if (message.data['event'] == scanJobFinishedEvent) {
      final jobId = message.data['job_id'];
      // A UUID, like the care branch's ids: it becomes a route and an API
      // path, so anything else is dropped (scan-2 audit L13).
      if (jobId is String && _uuidPattern.hasMatch(jobId)) {
        unawaited(_routeScanResult(jobId, isColdStart: isColdStart));
      }
      return;
    }

    // A care reminder carries `care_task_uuid`/`plant_uuid`/`task_type`/
    // `my_plants`/`count` and no `topic_id`, so it must be recognised
    // before the forum parse below discards it as unroutable.
    if (message.data['event'] == careTaskDueEvent) {
      unawaited(
        _routeCareReminder(
          careTargetOf(message.data),
          isColdStart: isColdStart,
        ),
      );
      return;
    }

    if (message.data['type'] == eventNoticeType) {
      final event = eventOfNotice(message.data);
      if (event != null) {
        unawaited(
          _routeEvent(event, message.messageId, isColdStart: isColdStart),
        );
      }
      return;
    }

    final topicId = _parseId(message.data['topic_id']);
    if (topicId == null) {
      // Malformed/unroutable payload (e.g. a future moderation_decided-
      // shaped message with no usable topic) — silent no-op, never a crash.
      return;
    }
    final postId = _parseId(message.data['post_id']);

    unawaited(_routeTopic(topicId, postId, isColdStart: isColdStart));
  }

  Future<void> _routeTopic(
    int topicId,
    int? postId, {
    required bool isColdStart,
  }) async {
    final router = routerAccessor();
    if (isColdStart) {
      router.go(AppRoutes.home);
    } else if (_areTabsCovered(router) && !await _uncoverTabs(router)) {
      tell?.call('Finish here first, then find it under Forum.');
      return;
    }
    unawaited(
      router.pushNamed(
        'forumTopic',
        pathParameters: {'id': '$topicId'},
        queryParameters: postId == null ? {} : {'postId': '$postId'},
      ),
    );
  }

  Future<void> _routeScanResult(
    String jobId, {
    required bool isColdStart,
  }) async {
    // Cold start: the result is auth-only, so wait for the launch session
    // restore or the router's redirect would send a signed-in user to login.
    final wait = awaitAuthRestore;
    if (isColdStart && wait != null) {
      final epoch = _epoch;
      try {
        await wait();
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[PUSH] Waiting for auth restore failed: $e');
        }
      }
      if (epoch != _epoch) return;
    }
    final router = routerAccessor();
    if (isColdStart) {
      router.go(AppRoutes.home);
    } else if (_showsScanResult(router, jobId)) {
      // Already open: pushing again would stack a second copy.
      return;
    }
    router.push(scanResultPath(jobId));
  }

  /// Whether the top-most route is the result of [jobId].
  static bool _showsScanResult(GoRouter router, String jobId) {
    final current = router.routerDelegate.currentConfiguration;
    return current.isNotEmpty &&
        router.state.matchedLocation == scanResultPath(jobId);
  }

  /// Routes a tapped local care reminder (payload `my-plants/{uuid}`) to
  /// its plant. Anything else is dropped.
  void routeLocalNotification(String? payload, {required bool isColdStart}) {
    final uuid = plantUuidOfPayload(payload);
    if (uuid == null || !_uuidPattern.hasMatch(uuid)) return;
    // Always awaits the restore: a launch tap can arrive both as the launch
    // details and as a tap, and either may run first.
    unawaited(
      _routeCareReminder(
        myPlantPath(uuid.toLowerCase()),
        isColdStart: isColdStart,
        alwaysAwaitAuth: true,
      ),
    );
  }

  Future<void> _routeCareReminder(
    String path, {
    required bool isColdStart,
    bool alwaysAwaitAuth = false,
  }) async {
    // Warm resume: the session was restored long ago (or the user is
    // signed out, and the login redirect is the right answer).
    final wait = awaitAuthRestore;
    if ((isColdStart || alwaysAwaitAuth) && wait != null) {
      final epoch = _epoch;
      try {
        await wait();
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[PUSH] Waiting for auth restore failed: $e');
        }
      }
      if (epoch != _epoch) return;
    }
    final router = routerAccessor();
    if (isColdStart) {
      router.go(AppRoutes.home);
    } else if (_shows(router, path)) {
      // Already open: pushing again would stack a second copy.
      return;
    }
    router.push(path);
  }

  /// The events being opened, until their pages are in view.
  final Set<EventOnScreen> _opening = {};

  /// The last event push that was tapped.
  String? _tapped;

  /// Opens [event] once, however often it is asked for: the message that
  /// launched the app can come as an opened one too, before or after.
  ///
  /// Whether or not it opens, what the app has of it is read again: once for a
  /// message, with the push's page waiting for the same answer.
  Future<void> _routeEvent(
    EventOnScreen event,
    String? messageId, {
    required bool isColdStart,
  }) async {
    if (!_opening.add(event)) return;
    try {
      // Still on the splash page, an opened message is the one that launched
      // the app.
      final isLaunch =
          isColdStart || _shows(routerAccessor(), AppRoutes.splash);
      final wait = awaitAuthRestore;
      if (isLaunch && wait != null) {
        final epoch = _epoch;
        try {
          await wait();
        } catch (e) {
          if (kDebugMode) {
            debugPrint('[PUSH] Waiting for auth restore failed: $e');
          }
        }
        if (epoch != _epoch) return;
      }
      // Its sheet takes any attempt to close it for a refusal, and that can
      // delete the account.
      if (isConsentRequired?.call() ?? false) return;
      final isRepeat = messageId != null && messageId == _tapped;
      _tapped = messageId;
      void refresh({bool isOpening = false}) {
        if (!isRepeat) refreshEvent?.call(event, isOpening: isOpening);
      }

      if (_isInView(event)) return refresh();
      final router = routerAccessor();
      if (isLaunch) {
        router.go(AppRoutes.home);
      } else if (!await _uncoverTabs(router)) {
        refresh();
        tell?.call('Finish here first, then find it under Events.');
        return;
      } else if (_isInView(event)) {
        return refresh();
      }
      // Before the page is there: one that finds nothing to refresh reads it.
      refresh(isOpening: true);
      unawaited(router.push(eventPath(event.slug, date: event.date)));
      // The page says that it is in view a frame or two later.
      for (var frame = 0; frame < 5 && !_isInView(event); frame++) {
        await WidgetsBinding.instance.endOfFrame;
      }
    } finally {
      _opening.remove(event);
    }
  }

  /// The pages that a push may close: they have nothing to lose. Any
  /// other stays, a new one too.
  ///
  /// A plant sends a changed schedule as it closes. Not here: scan results,
  /// whose Dismiss moves on to My Plants when it is done, and the forum photos,
  /// where a failed deletion would go untold.
  static const Set<String> _closable = {
    AppRoutes.settings,
    AppRoutes.careList,
    AppRoutes.myPlant,
  };

  /// Whether a page is over the tabs. Not where there are none under it, nor for
  /// a dialog or a sheet: the tabs can be shown with those above.
  static bool _areTabsCovered(GoRouter router) {
    final pages = router.routerDelegate.currentConfiguration.matches;
    return pages.isNotEmpty &&
        pages.last is! ShellRouteMatch &&
        pages.any((page) => page is ShellRouteMatch);
  }

  /// Closes the pages that cover the tabs, all of them or, if there is anything
  /// else among them, none. What is to open is inside the tabs, and the router
  /// cannot show those a second time above such a page: the two would have the
  /// same key.
  ///
  /// False if they stay.
  Future<bool> _uncoverTabs(GoRouter router) async {
    final delegate = router.routerDelegate;
    final pages = delegate.currentConfiguration.matches;
    if (pages.isEmpty || pages.last is ShellRouteMatch) return true;
    final tabs = pages.lastIndexWhere((page) => page is ShellRouteMatch);
    final closable = {
      for (final page in pages.skip(tabs + 1))
        if (page case RouteMatch(
          :final route,
        ) when _closable.contains(route.path))
          page.pageKey,
    };

    final navigator = delegate.navigatorKey.currentState;
    final routes = navigator == null ? null : RootRoutes.of(navigator);
    if (navigator == null || routes == null) return false;
    final above = tabs < 0
        ? routes
        : routes
              .skipWhile((route) => _keyOf(route) != pages[tabs].pageKey)
              .skip(1)
              .toList();
    // A dialog or a sheet has no key, and a page not yet built is missing.
    if (above.length != pages.length - tabs - 1 ||
        !above.every(
          (route) =>
              closable.contains(_keyOf(route)) &&
              !route.willHandlePopInternally &&
              route.popDisposition != RoutePopDisposition.doNotPop,
        )) {
      return false;
    }

    if (tabs < 0) {
      router.go(AppRoutes.home);
    } else {
      // At once, so that nothing can come in between.
      for (var i = 0; i < above.length; i++) {
        navigator.pop();
      }
    }
    // For the page underneath to say that it is in view.
    await WidgetsBinding.instance.endOfFrame;
    return true;
  }

  static LocalKey? _keyOf(Route<dynamic> route) => switch (route.settings) {
    Page(:final key) => key,
    _ => null,
  };

  /// Also by its address: a page still loading, or of an event that is gone,
  /// does not say what it shows.
  bool _isInView(EventOnScreen event) =>
      (isEventInView?.call(event) ?? false) ||
      _addressOf(routerAccessor()) == eventPath(event.slug, date: event.date);

  static String? _addressOf(GoRouter router) =>
      router.routerDelegate.currentConfiguration.isEmpty
      ? null
      : router.state.uri.toString();

  /// Whether the top-most route is [path].
  static bool _shows(GoRouter router, String path) {
    final current = router.routerDelegate.currentConfiguration;
    return current.isNotEmpty && router.state.matchedLocation == path;
  }

  /// Stops listening. Called on provider disposal — this service is scoped
  /// to the app's lifetime, not to login/logout like `PushRegistrationService`.
  void detach() {
    _epoch++;
    _openedAppSubscription?.cancel();
    _openedAppSubscription = null;
    _localTapSubscription?.cancel();
    _localTapSubscription = null;
  }
}

/// The `event` of a care-reminder push (`CARE_REMINDER_EVENT` in
/// `backend/apps/garden_calendar/constants.py`).
const String careTaskDueEvent = 'care_task_due';

/// The `event` of a finished scan job push (`SCAN_JOB_FINISHED_EVENT` in the
/// backend scans app); its data also carries `job_id` and `status`.
const String scanJobFinishedEvent = 'scan_job_finished';

/// The `type` of an event notice (`backend/apps/events_host/tasks.py`). It has
/// no `event`; its data also carries `event_slug`, `kind` and, when it is about
/// one date, `event_date`.
const String eventNoticeType = 'event_notice';

/// The event, and the date if there is a usable one, that an event notice is
/// about. Null when its address is not one: it becomes a route and an API path.
EventOnScreen? eventOfNotice(Map<String, dynamic> data) {
  final slug = data['event_slug'];
  if (slug is! String || !_eventSlugPattern.hasMatch(slug)) return null;
  final date = data['event_date'];
  return (
    slug: slug,
    date: date is String && _uuidPattern.hasMatch(date)
        ? date.toLowerCase()
        : null,
  );
}

final RegExp _eventSlugPattern = RegExp(
  r'^[a-z0-9_-]{1,120}$',
  caseSensitive: false,
);

/// Where a care-reminder push opens (its data keys are documented at the
/// payload in `backend/apps/garden_calendar/tasks.py`): the Garden when its
/// (first) task's plant is not a My Plants plant (`my_plants` is not "1":
/// a garden-bed plant, whose My Plants page would say "not found") or the
/// task is not a watering or fertilizing one, which My Plants does not
/// show; else the Care list when it covers several tasks or names no
/// well-formed plant, otherwise that plant's page. A push without
/// `my_plants` (a server from before it was sent) opens the Garden: it
/// cannot say the plant is in My Plants, and the Garden always opens, as
/// every care push did before My Plants. A push without `task_type` skips
/// the type check. The uuid is only a hint: the page says so when the
/// plant is not the user's.
String careTargetOf(Map<String, dynamic> data) {
  if (data['my_plants'] != '1') return AppRoutes.garden;
  final type = data['task_type'];
  if (type is String && type.isNotEmpty && !_myPlantsTaskTypes.contains(type)) {
    return AppRoutes.garden;
  }
  final count = int.tryParse('${data['count'] ?? ''}');
  final raw = data['plant_uuid'];
  if ((count == null || count <= 1) &&
      raw is String &&
      _uuidPattern.hasMatch(raw)) {
    return myPlantPath(raw.toLowerCase());
  }
  return AppRoutes.careList;
}

/// The task types My Plants shows and reminds about.
const Set<String> _myPlantsTaskTypes = {'watering', 'fertilizing'};

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Parses an FCM data-payload value as an int. FCM data values are always
/// strings, but a missing key must be treated as absent — not as an empty
/// string that happens to fail the same parse — so this checks for `null`
/// before ever calling `.toString()`.
int? _parseId(dynamic raw) {
  if (raw == null) return null;
  return int.tryParse(raw.toString());
}

/// Singleton service provider, mirroring `pushRegistrationServiceProvider`'s
/// manual style. Constructed once and watched (not read) from
/// `MyApp.build()` so its cold-start/warm-resume listeners live for the
/// app's whole lifetime.
final pushMessageRouterServiceProvider = Provider<PushMessageRouterService>((
  ref,
) {
  final service = PushMessageRouterService(
    () => ref.read(appRouterProvider),
    awaitAuthRestore: ref.read(authRestoreWaiterProvider),
    isEventInView: (event) =>
        ref.read(shownEventProvider.notifier).isShowing(event),
    refreshEvent: ref.read(refreshEventProvider),
    isConsentRequired: () => ref.read(authServiceProvider).consentRequired,
    tell: (text) => rootScaffoldMessengerKey.currentState?.showSnackBar(
      SnackBar(behavior: SnackBarBehavior.floating, content: Text(text)),
    ),
    localTaps: ref.read(localNotificationTapsProvider),
    localLaunchPayload: ref.read(localNotificationLaunchPayloadProvider),
  );
  ref.onDispose(service.detach);
  return service;
});

/// How long a cold-start care tap waits for the launch session restore
/// before giving up and routing anyway (the login redirect then applies).
const Duration authRestoreTimeout = Duration(seconds: 15);

/// Whether the launch-time session restore has settled: signed in (JWT in
/// hand), signed out (no Firebase user to exchange), or the exchange failed
/// (`AuthService` keeps the Firebase user and sets an error). A Firebase
/// user with no JWT and no error is a restore still in flight.
bool authRestoreSettled(AuthState state) =>
    state.isAuthenticated || state.firebaseUser == null || state.error != null;

/// Builds the [PushMessageRouterService.awaitAuthRestore] function: it
/// completes at once when [authRestoreSettled], otherwise on the first auth
/// state that is, or after [timeout].
final authRestoreWaiterProvider = Provider<Future<void> Function()>((ref) {
  return () => waitForAuthRestore(ref);
});

/// See [authRestoreWaiterProvider].
Future<void> waitForAuthRestore(
  Ref ref, {
  Duration timeout = authRestoreTimeout,
}) async {
  if (authRestoreSettled(ref.read(authServiceProvider))) return;
  final settled = Completer<void>();
  final subscription = ref.listen<AuthState>(authServiceProvider, (_, next) {
    if (authRestoreSettled(next) && !settled.isCompleted) settled.complete();
  });
  try {
    await settled.future.timeout(timeout, onTimeout: () {});
  } finally {
    subscription.close();
  }
}
