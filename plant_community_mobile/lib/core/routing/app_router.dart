import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../core/theme/theme_preview_screen.dart';
import '../../features/splash/splash_screen.dart';
import '../../shared/root_navigator.dart';
import '../../features/home/home_page.dart';
import '../../features/auth/login_screen.dart';
import '../../features/auth/register_screen.dart';
import '../../features/scan/capture_steps.dart';
import '../../features/scan/scan_result_screen.dart';
import '../../features/scan/scan_screen.dart';
import '../../features/profile/edit_profile_screen.dart';
import '../../features/profile/profile_screen.dart';
import '../../features/settings/delete_account_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/care/care_screen.dart';
import '../../features/blog/screens/blog_list_screen.dart';
import '../../features/blog/screens/blog_post_screen.dart';
import '../../features/events/screens/event_form_screen.dart';
import '../../features/events/screens/event_screen.dart';
import '../../features/events/screens/events_screen.dart';
import '../../features/forum/forum_screen.dart';
import '../../features/forum/screens/forum_bookmarks_screen.dart';
import '../../features/forum/screens/forum_my_images_screen.dart';
import '../../features/forum/screens/forum_topics_screen.dart';
import '../../features/forum/screens/forum_unlock_screen.dart';
import '../../features/forum/screens/forum_thread_screen.dart';
import '../../features/forum/screens/forum_composer_screen.dart';
import '../../features/forum/screens/forum_conversation_screen.dart';
import '../../features/forum/screens/forum_conversations_screen.dart';
import '../../features/forum/screens/forum_new_group_screen.dart';
import '../../features/forum/screens/forum_notifications_screen.dart';
import '../../features/forum/screens/forum_search_screen.dart';
import '../../features/forum/screens/forum_user_profile_screen.dart';
import '../../features/my_plants/screens/care_list_screen.dart';
import '../../features/my_plants/screens/my_plants_screen.dart';
import '../../features/my_plants/widgets/card_morph_page.dart';
import '../../features/my_plants/screens/plant_screen.dart';
import '../../features/garden/garden_screen.dart';

import '../../services/auth_service.dart';
import 'error_screen.dart';
import 'main_shell.dart';
import 'root_routes.dart';

part 'app_router.g.dart';

/// The path of one scan job's result screen.
String scanResultPath(String id) => '${AppRoutes.scanResult}/$id';

/// The full result of a scan, behind the short card's View:
/// `/scans/<id>/full`.
String scanFullResultPath(String id) => '${scanResultPath(id)}/full';

/// The page of the event [slug], on [date] (a date's uuid) or on its next one.
/// Open it with `push`: Back then returns to the list, thread or forum page.
String eventPath(String slug, {String? date}) => Uri(
  path: '${AppRoutes.events}/${Uri.encodeComponent(slug)}',
  queryParameters: date == null ? null : {'date': date},
).toString();

/// The form for a new event. Not protected, like [editEventPath]: the form says
/// who can use it, and it stays, with what was typed, when the session ends
/// under it.
const newEventPath = '${AppRoutes.events}/new';

/// The form that edits the event [slug]. It comes back to the event's page.
String editEventPath(String slug) => '${eventPath(slug)}/edit';

/// App route paths
abstract class AppRoutes {
  static const splash = '/';
  static const home = '/home';
  static const camera = '/camera';
  // A finished background scan, opened by job id: `/scans/<id>` (use
  // [scanResultPath]). Auth-only: the job and its photos are the caller's own.
  static const scanResult = '/scans';
  static const settings = '/settings';
  // Auth routes. Reachable from the Profile tab's signed-out state; the
  // redirect below bounces an already-authenticated user off both.
  static const login = '/login';
  static const register = '/register';
  // `profile` has a screen and is a shell branch root.
  static const profile = '/profile';
  // Auth-only: edits the caller's own bio and avatar (todo 455). Top-level,
  // outside the shell, so it is NOT a branch root and the redirect is safe.
  static const editProfile = '/profile/edit';
  // The care schedule (todo 386): nested under the Home tab, opened from its
  // feature grid and from a tapped care-reminder push. Auth-only.
  static const garden = '/garden';
  // Phase 2 feature routes
  static const care = '/care';
  // Auth-only: the disease-requests API is IsAuthenticated (todo 444).
  // Nested under the Home tab, opened from its feature grid.
  static const diagnose = '/diagnose';
  // Blog (todo 385): nested under the Home tab, opened from its feature
  // grid. `?tag=` narrows the list (the care guides use `care-guide`).
  static const blog = '/blog';

  /// The Events tab; one event is [eventPath]. Open to everyone.
  static const events = '/events';
  static const forum = '/forum';
  // Auth-only: the notifications feed is the caller's own inbox and the
  // backend 401s an anonymous request, which the screen could only render as
  // a Retry dead-end (audit 2026-09-04 M6).
  static const forumNotifications = '/forum/notifications';
  // Auth-only for the same reason: the DM inbox and every thread under it
  // are the caller's own private messages (todo 339).
  static const forumMessages = '/forum/messages';
  // Auth-only, same reason: group DM threads live under their own prefix so
  // `/forum/messages/:username` can never swallow `new` or a numeric id as
  // a member name (todo 350).
  static const forumGroups = '/forum/groups';
  static const forumNewGroup = '/forum/groups/new';
  // Auth-only: the bookmarks list is the caller's own (todo 341).
  static const forumBookmarks = '/forum/bookmarks';
  // Auth-only: the caller's own forum photo library (todo 374).
  static const forumMyImages = '/forum/my-photos';

  /// The My Plants tab.
  static const collection = '/collection';

  /// Prefix of the My Plants pages pushed over the tabs.
  static const myPlants = '/my-plants';

  /// The Care list (Today / Upcoming / Done). Declared before [myPlant] so
  /// `care` is never read as a plant uuid.
  static const careList = '/my-plants/care';

  /// One plant's expanded card; build paths with [myPlantPath].
  static const myPlant = '/my-plants/:uuid';
}

/// The expanded card of plant [uuid].
String myPlantPath(String uuid) => '${AppRoutes.myPlants}/$uuid';

// Protected routes that require authentication
// NB: AppRoutes.profile is deliberately ABSENT. It is a shell branch root,
// and redirecting out of a branch root desyncs StatefulShellRoute's branch
// index. ProfileScreen gates itself and renders a sign-in CTA when signed
// out -- the same shape MyPlantsScreen already uses (todo 384).
const _protectedRoutes = {
  AppRoutes.garden,
  AppRoutes.diagnose,
  AppRoutes.camera,
  AppRoutes.forumNotifications,
  AppRoutes.forumMessages,
  AppRoutes.forumBookmarks,
  AppRoutes.forumMyImages,
  AppRoutes.editProfile,
};
// Parameterised protected routes (`/forum/messages/:username`) can't be
// matched by the exact-path set above; guard them by prefix.
const _protectedPrefixes = {
  AppRoutes.forumMessages,
  AppRoutes.forumGroups,
  AppRoutes.scanResult,
  AppRoutes.myPlants,
};

/// Whether the router sends a signed-out visitor from [path] to sign-in.
bool isProtectedPath(String path) =>
    _protectedRoutes.contains(path) ||
    _protectedPrefixes.any((p) => path.startsWith('$p/'));

/// Router provider for the app
@riverpod
GoRouter appRouter(Ref ref) {
  // Re-run redirects when auth status flips without rebuilding the whole router.
  // Watching the auth provider here would recreate GoRouter on every auth change
  // and discard navigation state; refreshListenable keeps the instance stable.
  final authChanged = ValueNotifier<int>(0);
  ref.listen(
    authServiceProvider.select((state) => state.isAuthenticated),
    (_, _) => authChanged.value++,
  );
  ref.onDispose(authChanged.dispose);

  // Auth routes that authenticated users should not see
  const authOnlyRoutes = {AppRoutes.login, AppRoutes.register};

  return GoRouter(
    navigatorKey: rootNavigatorKey,
    observers: [RootRoutes()],
    initialLocation: AppRoutes.splash,
    debugLogDiagnostics: kDebugMode,
    refreshListenable: authChanged,
    redirect: (context, state) {
      final isAuthenticated = ref.read(authServiceProvider).isAuthenticated;
      final location = state.uri.path;

      // Redirect unauthenticated users away from protected routes
      if (!isAuthenticated && isProtectedPath(location)) {
        return AppRoutes.login;
      }

      // Redirect authenticated users away from login/register.
      // PROFILE, not home: someone who has just signed in is there to be
      // signed in, and the profile tab is what shows it. Build 8 sent them to
      // Home and the owner asked for Profile. This also has to agree with
      // `dismissAfterAuth`, which handles the PUSHED case the redirect cannot
      // see — if the two disagree, where you land depends on how you happened
      // to reach the sign-in screen.
      if (isAuthenticated && authOnlyRoutes.contains(location)) {
        return AppRoutes.profile;
      }

      return null; // No redirect
    },
    routes: [
      GoRoute(
        path: AppRoutes.splash,
        name: 'splash',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: const SplashScreen(),
        ),
      ),
      // Primary navigation shell. Branch ORDER is index-aligned with
      // MainShell.destinations -- goBranch() addresses branches positionally,
      // so reordering one without the other silently swaps two tabs.
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) => MainShell(
          navigationShell: navigationShell,
          location: state.uri.path,
        ),
        branches: [
          // 0 Home -- /care, /diagnose and /blog hang off the Home feature
          // grid, so they keep the bar. /garden is on the root navigator
          // (below), opened from a plant's menu, My Plants or a care push.
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.home,
                name: 'home',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const HomePage(),
                ),
              ),
              GoRoute(
                path: AppRoutes.care,
                name: 'care',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const CareScreen(),
                ),
              ),
              GoRoute(
                path: AppRoutes.diagnose,
                name: 'diagnose',
                // The scan opens in diagnose mode; the old screen is gone.
                redirect: (_, _) => '${AppRoutes.camera}?mode=diagnose',
              ),
              GoRoute(
                path: AppRoutes.blog,
                name: 'blog',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: BlogListScreen(
                    tag: state.uri.queryParameters['tag'],
                    title: state.extra is String ? state.extra as String : null,
                  ),
                ),
              ),
              GoRoute(
                path: '${AppRoutes.blog}/:slug',
                name: 'blogPost',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: BlogPostScreen(
                    slug: state.pathParameters['slug'] ?? '',
                    initialTitle: state.extra is String
                        ? state.extra as String
                        : null,
                  ),
                ),
              ),
            ],
          ),
          // 1 My Plants
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.collection,
                name: 'collection',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const MyPlantsScreen(),
                ),
              ),
            ],
          ),
          // 2 Events
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.events,
                name: 'events',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const EventsScreen(),
                ),
                routes: [
                  // Before `:slug`, which would take it for an event. Forms
                  // cover the bar: a tab must not be a way out of one.
                  GoRoute(
                    path: 'new',
                    name: 'newEvent',
                    parentNavigatorKey: rootNavigatorKey,
                    pageBuilder: (context, state) => _buildPageWithTransition(
                      context: context,
                      state: state,
                      child: const EventFormScreen.create(),
                    ),
                  ),
                  GoRoute(
                    path: ':slug/edit',
                    name: 'editEvent',
                    parentNavigatorKey: rootNavigatorKey,
                    pageBuilder: (context, state) => _buildPageWithTransition(
                      context: context,
                      state: state,
                      child: EventFormScreen.edit(
                        state.pathParameters['slug']!,
                      ),
                    ),
                  ),
                  GoRoute(
                    path: ':slug',
                    name: 'event',
                    pageBuilder: (context, state) => _buildPageWithTransition(
                      context: context,
                      state: state,
                      child: EventScreen(
                        slug: state.pathParameters['slug']!,
                        date: state.uri.queryParameters['date'],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          // 3 Forum -- the whole feature stays in one branch so its own internal
          // navigation (boards, threads, DMs) keeps the nav bar and its own back
          // stack. `forumNewGroup` must stay BEFORE `forumGroupConversation`.
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.forum,
                name: 'forum',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const ForumScreen(),
                ),
              ),
              // A password forum's unlock (spec §7.4); `extra` is the forum's
              // title. Declared before its `/forum/boards/:slug` sibling. A
              // guest who arrives here gets the screen's sign-in prompt.
              GoRoute(
                path: '/forum/boards/:slug/unlock',
                name: 'forumUnlock',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: ForumUnlockScreen(
                    boardSlug: state.pathParameters['slug'] ?? '',
                    boardTitle: state.extra is String
                        ? state.extra as String
                        : null,
                  ),
                ),
              ),
              GoRoute(
                path: '/forum/boards/:slug',
                name: 'forumBoard',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: ForumTopicsScreen(
                    boardSlug: state.pathParameters['slug'] ?? '',
                    boardTitle: state.extra is String
                        ? state.extra as String
                        : null,
                  ),
                ),
              ),
              GoRoute(
                path: '/forum/topics/:id',
                name: 'forumTopic',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: ForumThreadScreen(
                    topicId:
                        int.tryParse(state.pathParameters['id'] ?? '') ?? 0,
                    initialTitle: state.extra is String
                        ? state.extra as String
                        : null,
                    highlightPostId: int.tryParse(
                      state.uri.queryParameters['postId'] ?? '',
                    ),
                  ),
                ),
              ),
              GoRoute(
                path: '/forum/compose',
                name: 'forumCompose',
                pageBuilder: (context, state) {
                  final args = state.extra;
                  return _buildPageWithTransition(
                    context: context,
                    state: state,
                    child: args is ForumComposeArgs
                        ? ForumComposerScreen(args: args)
                        : ErrorScreen(
                            error: Exception('Missing composer arguments'),
                          ),
                  );
                },
              ),
              GoRoute(
                path: AppRoutes.forumNotifications,
                name: 'forumNotifications',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const ForumNotificationsScreen(),
                ),
              ),
              GoRoute(
                path: AppRoutes.forumMessages,
                name: 'forumMessages',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const ForumConversationsScreen(),
                ),
              ),
              GoRoute(
                path: AppRoutes.forumBookmarks,
                name: 'forumBookmarks',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const ForumBookmarksScreen(),
                ),
              ),
              GoRoute(
                path: '${AppRoutes.forumMessages}/:username',
                name: 'forumConversation',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: ForumConversationScreen(
                    username: state.pathParameters['username'] ?? '',
                  ),
                ),
              ),
              // Declared BEFORE the `:id` route: go_router takes the first match, and
              // `:id` would otherwise capture the literal `new`.
              GoRoute(
                path: AppRoutes.forumNewGroup,
                name: 'forumNewGroup',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const ForumNewGroupScreen(),
                ),
              ),
              GoRoute(
                path: '${AppRoutes.forumGroups}/:id',
                name: 'forumGroupConversation',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: ForumConversationScreen(
                    conversationId:
                        int.tryParse(state.pathParameters['id'] ?? '') ?? 0,
                  ),
                ),
              ),
              GoRoute(
                path: '/forum/search',
                name: 'forumSearch',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const ForumSearchScreen(),
                ),
              ),
              // Deliberately NOT in _protectedRoutes: the backend's PublicProfileView
              // is AllowAny, so an unauthenticated viewer can see a public profile.
              GoRoute(
                path: '/forum/users/:username',
                name: 'forumUserProfile',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: ForumUserProfileScreen(
                    username: state.pathParameters['username'] ?? '',
                  ),
                ),
              ),
            ],
          ),
          // 4 Profile
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.profile,
                name: 'profile',
                pageBuilder: (context, state) => _buildPageWithTransition(
                  context: context,
                  state: state,
                  child: const ProfileScreen(),
                ),
              ),
            ],
          ),
        ],
      ),
      // OUTSIDE the shell, on the root navigator: these cover the nav bar
      // entirely. Capture and auth are full-screen tasks, and popping returns
      // to whichever tab the user came from with its stack intact.
      GoRoute(
        path: AppRoutes.camera,
        name: 'camera',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: ScanScreen(
            // A re-scan (`plant=<uuid>`) is always a diagnosis.
            initialMode:
                state.uri.queryParameters['mode'] == 'identify' &&
                    state.uri.queryParameters['plant'] == null
                ? ScanMode.identify
                : ScanMode.diagnose,
            plantUuid: state.uri.queryParameters['plant'],
          ),
        ),
      ),
      // My Plants' pages cover the tab bar, as in the mockups. `care` comes
      // first so it is never matched as a plant uuid.
      GoRoute(
        path: AppRoutes.careList,
        name: 'careList',
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: CareListScreen(initialTab: CareListScreen.tabOf(state.uri)),
        ),
      ),
      // Auth-only (_protectedRoutes): the plants and tasks are the
      // caller's own. Reached from a plant's "···" menu ("Other care
      // tasks"), the one place that adds plants by hand and adds,
      // completes or skips tasks other than watering and feeding.
      GoRoute(
        path: AppRoutes.garden,
        name: 'garden',
        // On the root navigator, like /my-plants/:uuid it is pushed
        // from: a push from there must land on top of the plant page
        // and Back must return to it.
        parentNavigatorKey: rootNavigatorKey,
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: const GardenScreen(),
        ),
      ),
      GoRoute(
        path: AppRoutes.myPlant,
        name: 'myPlant',
        parentNavigatorKey: rootNavigatorKey,
        // Morphs out of the tapped tile (its `extra`); fades otherwise.
        pageBuilder: (context, state) => CardMorphPage.forRoute(
          context,
          state,
          PlantScreen(uuid: state.pathParameters['uuid']!),
        ),
      ),
      // Top-level on the root navigator, like the camera: the result of a
      // background scan job, opened from the status pill or a push.
      GoRoute(
        path: '${AppRoutes.scanResult}/:id',
        name: 'scanResult',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: ScanResultScreen(jobId: state.pathParameters['id']!),
        ),
        routes: [
          GoRoute(
            path: 'full',
            name: 'scanFullResult',
            pageBuilder: (context, state) => _buildPageWithTransition(
              context: context,
              state: state,
              child: ScanFullResultScreen(jobId: state.pathParameters['id']!),
            ),
          ),
        ],
      ),
      // Top-level (outside the shell), like settings: it is pushed from the
      // Profile tab, not from inside the forum branch.
      GoRoute(
        path: AppRoutes.forumMyImages,
        name: 'forumMyImages',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: const ForumMyImagesScreen(),
        ),
      ),
      // Pushed from the Profile tab and the onboarding checklist (todo 455).
      GoRoute(
        path: AppRoutes.editProfile,
        name: 'editProfile',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: const EditProfileScreen(),
        ),
      ),
      GoRoute(
        path: AppRoutes.settings,
        name: 'settings',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: const SettingsScreen(),
        ),
      ),
      // Deliberately NOT in _protectedRoutes: the sign-out after a deletion
      // would redirect off this page and drop its final dialog. The screen
      // gates itself (Plan B task 10).
      GoRoute(
        path: DeleteAccountScreen.routePath,
        name: 'deleteAccount',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: const DeleteAccountScreen(),
        ),
      ),
      GoRoute(
        path: AppRoutes.login,
        name: 'login',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: const LoginScreen(),
        ),
      ),
      GoRoute(
        path: AppRoutes.register,
        name: 'register',
        pageBuilder: (context, state) => _buildPageWithTransition(
          context: context,
          state: state,
          child: const RegisterScreen(),
        ),
      ),
      if (kDebugMode)
        GoRoute(
          path: ThemePreviewScreen.routePath,
          builder: (context, state) => const ThemePreviewScreen(),
        ),
    ],
    errorBuilder: (context, state) => ErrorScreen(error: state.error),
  );
}

/// Build page with fade transition.
///
/// The fade length here is coupled to `test/routing/navigation_shell_test.dart`,
/// which pumps past it (`_settle`) to see the shell mount. Lengthen the
/// transition beyond that and those tests start reporting "no NavigationBar"
/// when the truth is "not yet" -- bump `_settle` in the same change.
CustomTransitionPage _buildPageWithTransition({
  required BuildContext context,
  required GoRouterState state,
  required Widget child,
}) {
  return CustomTransitionPage(
    key: state.pageKey,
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      return FadeTransition(opacity: animation, child: child);
    },
  );
}
