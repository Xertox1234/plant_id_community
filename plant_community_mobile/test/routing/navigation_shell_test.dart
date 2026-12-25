import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/routing/main_shell.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/auth/login_screen.dart';
import 'package:plant_community_mobile/features/blog/models/blog_post.dart';
import 'package:plant_community_mobile/features/blog/screens/blog_list_screen.dart';
import 'package:plant_community_mobile/features/blog/screens/blog_post_screen.dart';
import 'package:plant_community_mobile/features/blog/services/blog_api.dart';
import 'package:plant_community_mobile/features/auth/register_screen.dart';
import 'package:plant_community_mobile/features/scan/scan_screen.dart';
import 'package:plant_community_mobile/features/my_plants/screens/my_plants_screen.dart';
import 'package:plant_community_mobile/features/events/screens/event_screen.dart';
import 'package:plant_community_mobile/features/events/screens/events_screen.dart';
import 'package:plant_community_mobile/features/forum/forum_screen.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/services/forum_sync_store.dart';
import 'package:plant_community_mobile/features/home/home_page.dart';
import 'package:plant_community_mobile/features/profile/profile_screen.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:plant_community_mobile/features/garden/garden_screen.dart';
import 'package:plant_community_mobile/features/garden/services/garden_api_service.dart';
import 'package:plant_community_mobile/features/my_plants/screens/plant_screen.dart';
import 'package:plant_community_mobile/services/firestore_service.dart';

import '../features/blog/support/fake_blog_api.dart';
import '../features/events/support/phone_matrix.dart';
import '../features/forum/support/forum_test_support.dart';
import '../features/garden/support/garden_test_support.dart';
import '../features/my_plants/support/my_plants_test_support.dart';

/// Longer than the 300ms fade on `_buildPageWithTransition`. At the 100ms
/// used elsewhere in test/routing the shell has not mounted yet and every
/// `find.byType(NavigationBar)` comes back empty -- which reads as "no nav
/// bar" rather than "not yet". Deliberately not `pumpAndSettle`:
/// docs/rules/flutter.md forbids it once a CachedNetworkImage is mounted,
/// and the forum feed mounts them.
const _settle = Duration(milliseconds: 400);

/// Advance past a route transition.
///
/// TWO pumps, not one: `pump(duration)` renders a single frame, and go_router
/// mounts the shell on the frame AFTER the navigation commits. With one pump
/// `find.byType(NavigationBar)` returns empty, which reads as "there is no nav
/// bar" when the truth is "not yet" -- the exact false negative these tests
/// exist to catch.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(_settle);
}

/// Reachability tests for the navigation shell (todo 384).
///
/// These assert what `find.text` cannot. Todo 383 item 11 recorded the lesson
/// the hard way: a widget test passed for months on a screen no user could
/// open, because `find.text` searches the widget TREE, not the screen, and says
/// nothing about whether anything navigates there. Every assertion here drives
/// a real tap on the real router and then checks where that landed — the thing
/// a user's thumb actually changes. See [GoRouterHarness.path] for why that is
/// `last.matchedLocation` and not the `uri.path` used elsewhere in this
/// directory.
///
/// The companion check is `scripts/check_flutter_route_reachability.py`, which
/// is static; this is the dynamic half.
void main() {
  /// Pump the PRODUCTION router — not a hand-built one. A stub router would
  /// prove only that the test's own wiring works.
  Future<GoRouterHarness> pumpShell(
    WidgetTester tester, {
    required bool loggedIn,
    List<Override> extraOverrides = const [],
    ThemeData? theme,
  }) async {
    final container = ProviderContainer(
      overrides: [
        ...extraOverrides,
        authServiceProvider.overrideWith(
          () => FakeAuthService(loggedIn: loggedIn),
        ),
        forumApiProvider.overrideWithValue(FakeForumApi()),
        eventsTestOverride(),
        blogApiProvider.overrideWithValue(
          FakeBlogApi(
            // Served in order: Home's newest-post card takes the first,
            // the blog list the second.
            pages: [
              BlogPostPage(items: [summary(1)], totalCount: 1),
              BlogPostPage(items: [summary(1)], totalCount: 1),
            ],
            posts: {
              'post-1': const BlogPost(id: 1, slug: 'post-1', title: 'Post 1'),
            },
          ),
        ),
        forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        // Signed in, ProfileScreen fetches GET /auth/user/. Unfaked it
        // 401s and Riverpod 3.x reschedules the failed fetch forever,
        // failing the test with a pending timer rather than an assertion
        // (docs/rules/flutter.md: every provider a mounted screen reads
        // must succeed).
        userProfileServiceProvider.overrideWith(
          () => FakeUserProfileService(username: 'tester'),
        ),
      ],
    );
    addTearDown(container.dispose);
    // appRouterProvider is autoDispose: hold the subscription BEFORE reading,
    // or the router is torn down and its refreshListenable never fires.
    container.listen(appRouterProvider, (_, _) {});
    final router = container.read(appRouterProvider);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(theme: theme, routerConfig: router),
      ),
    );

    // Skip the splash animation straight to the shell.
    router.go(AppRoutes.home);
    await settle(tester);
    return GoRouterHarness(router);
  }

  /// Tap a shell tab by its icon, scoped to the NavigationBar so an identically
  /// named AppBar title (ProfileScreen's is literally 'Profile') can't be hit
  /// by accident.
  Future<void> tapTab(WidgetTester tester, IconData icon) async {
    final target = find.descendant(
      of: find.byType(NavigationBar),
      matching: find.byIcon(icon),
    );
    expect(
      target,
      findsOneWidget,
      reason:
          'no NavigationBar destination showing $icon — a user cannot '
          'switch to that tab',
    );
    await tester.tap(target);
    await settle(tester);
  }

  group('navigation shell reachability', () {
    testWidgets('the shell renders a destination for every branch', (
      tester,
    ) async {
      await pumpShell(tester, loggedIn: false);

      expect(find.byType(NavigationBar), findsOneWidget);
      // Guards against a branch being added to the router with no way in.
      expect(
        find.byType(NavigationDestination),
        findsNWidgets(MainShell.destinations.length),
      );

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('every top-level destination is reachable signed OUT', (
      tester,
    ) async {
      final h = await pumpShell(tester, loggedIn: false);
      expect(h.path, AppRoutes.home);
      expect(find.byType(HomePage), findsOneWidget);

      await tapTab(tester, LucideIcons.leaf);
      expect(h.path, AppRoutes.collection);
      expect(find.byType(MyPlantsScreen), findsOneWidget);

      await tapTab(tester, LucideIcons.calendarDays);
      expect(h.path, AppRoutes.events);
      expect(find.byType(EventsScreen), findsOneWidget);

      await tapTab(tester, LucideIcons.messagesSquare);
      expect(h.path, AppRoutes.forum);
      expect(find.byType(ForumScreen), findsOneWidget);

      await tapTab(tester, LucideIcons.user);
      expect(h.path, AppRoutes.profile);
      expect(find.byType(ProfileScreen), findsOneWidget);

      await tapTab(tester, LucideIcons.house);
      expect(h.path, AppRoutes.home);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('each_tab_opens_its_own_screen', (tester) async {
      final h = await pumpShell(tester, loggedIn: false);
      const screens = {
        'Home': HomePage,
        'My Plants': MyPlantsScreen,
        'Events': EventsScreen,
        'Forum': ForumScreen,
        'Profile': ProfileScreen,
      };
      expect(MainShell.destinations.map((d) => d.label), screens.keys);

      // By position: the bar opens a branch by its index, not its name.
      for (final (i, d) in MainShell.destinations.indexed) {
        await tester.tap(find.byType(NavigationDestination).at(i));
        await settle(tester);
        expect(h.path, d.route);
        expect(find.byType(screens[d.label]!), findsOneWidget);
      }

      await tester.pump(const Duration(seconds: 4));
    });

    for (final width in [320.0, 360.0]) {
      final name = 'five_tabs_fit_at_${width.toInt()}_and_200_percent';
      testWidgets(name, (tester) async {
        await loadAppFonts();
        tester.view.physicalSize = Size(width, 640);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await pumpShell(
          tester,
          loggedIn: false,
          theme: AppTheme.build(Brightness.dark, AppDensity.cozy),
        );
        final tabs = find.byType(NavigationDestination);
        expect(tabs, findsNWidgets(5));

        // Each tab in turn: the selected label is the widest.
        for (final (selected, _) in MainShell.destinations.indexed) {
          await tester.tap(tabs.at(selected));
          await settle(tester);
          for (final (i, d) in MainShell.destinations.indexed) {
            final tab = tester.getRect(tabs.at(i));
            expect(tab.height, greaterThanOrEqualTo(48), reason: d.label);
            final words = tester
                .renderObjectList<RenderParagraph>(
                  find.descendant(
                    of: tabs.at(i),
                    matching: find.byType(RichText),
                  ),
                )
                .firstWhere((p) => p.text.toPlainText() == d.label);
            final box = words.localToGlobal(Offset.zero) & words.size;
            expect(tab.expandToInclude(box), tab, reason: d.label);
            expect(
              words.size.height,
              lessThan(20),
              reason: '${d.label} takes one line',
            );
          }
        }
        expect(tester.takeException(), isNull);

        await tester.pump(const Duration(seconds: 4));
      });
    }

    testWidgets('every top-level destination is reachable signed IN', (
      tester,
    ) async {
      final h = await pumpShell(tester, loggedIn: true);

      await tapTab(tester, LucideIcons.leaf);
      expect(h.path, AppRoutes.collection);

      await tapTab(tester, LucideIcons.calendarDays);
      expect(h.path, AppRoutes.events);

      await tapTab(tester, LucideIcons.messagesSquare);
      expect(h.path, AppRoutes.forum);

      // Signed in this must NOT bounce to /login either.
      await tapTab(tester, LucideIcons.user);
      expect(h.path, AppRoutes.profile);

      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('the Identify centre action', () {
    testWidgets('opens the camera and can be left without force-quitting', (
      tester,
    ) async {
      final h = await pumpShell(tester, loggedIn: true);

      // Land on a tab that is NOT Home, so the pop target is unambiguous.
      await tapTab(tester, LucideIcons.messagesSquare);
      expect(h.path, AppRoutes.forum);

      await tester.tap(find.byKey(MainShell.identifyFabKey));
      await settle(tester);
      expect(h.path, AppRoutes.camera);
      expect(find.byType(ScanScreen), findsOneWidget);

      // Todo 384 finding 5: Home used `context.go`, which REPLACES the stack,
      // so canPop() was false, the bare AppBar drew no back button and
      // force-quitting was the only way out. `push` is what makes this pass.
      expect(
        h.router.canPop(),
        isTrue,
        reason: 'the camera must be poppable or the user is stranded',
      );

      h.router.pop();
      await settle(tester);

      // Back on the shell, on the tab we left from — not reset to Home.
      expect(h.path, AppRoutes.forum);
      expect(find.byType(NavigationBar), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('the camera covers the nav bar while capturing', (
      tester,
    ) async {
      final h = await pumpShell(tester, loggedIn: true);
      // Home hides the Identify FAB (its own check row does that job), so
      // start from a tab that shows it.
      await tapTab(tester, LucideIcons.messagesSquare);

      await tester.tap(find.byKey(MainShell.identifyFabKey));
      await settle(tester);

      expect(h.path, AppRoutes.camera);
      // /camera sits on the ROOT navigator, outside every branch, so capture
      // is full-screen rather than framed by a tab bar.
      expect(find.byType(NavigationBar), findsNothing);

      await tester.pump(const Duration(seconds: 4));
    });
    testWidgets('signed out, the Identify action lands on login', (
      tester,
    ) async {
      final h = await pumpShell(tester, loggedIn: false);
      // Home hides the Identify FAB (its own check row does that job), so
      // start from a tab that shows it.
      await tapTab(tester, LucideIcons.messagesSquare);

      await tester.tap(find.byKey(MainShell.identifyFabKey));
      await settle(tester);
      expect(h.path, AppRoutes.login);

      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('sign-in is reachable from a cold launch (todo 384 AC 4)', () {
    testWidgets('Profile tab -> Sign in reaches the real LoginScreen', (
      tester,
    ) async {
      final h = await pumpShell(tester, loggedIn: false);

      await tapTab(tester, LucideIcons.user);
      expect(h.path, AppRoutes.profile);

      // The signed-out profile must offer sign-in rather than the old
      // "Failed to load profile" + permanently-failing Retry.
      expect(find.text('Failed to load profile'), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await settle(tester);

      expect(h.path, AppRoutes.login);
      // Not the PlaceholderScreen that used to say "Login screen coming soon".
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.textContaining('coming soon'), findsNothing);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('Profile tab -> Create an account reaches RegisterScreen', (
      tester,
    ) async {
      final h = await pumpShell(tester, loggedIn: false);

      await tapTab(tester, LucideIcons.user);
      await tester.tap(
        find.widgetWithText(OutlinedButton, 'Create an account'),
      );
      await settle(tester);

      expect(h.path, AppRoutes.register);
      expect(find.byType(RegisterScreen), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('sign-in and register link to each other', (tester) async {
      final h = await pumpShell(tester, loggedIn: false);

      await tapTab(tester, LucideIcons.user);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await settle(tester);
      expect(h.path, AppRoutes.login);

      await tester.tap(find.textContaining("Don't have an account"));
      await settle(tester);
      expect(h.path, AppRoutes.register);

      // ensureVisible, not a bare tap: flutter_test's default surface is
      // 800x600, SHORTER than any phone it ships to, and the register form is
      // tall enough that this link sits at y=632 -- off the test viewport but
      // perfectly visible on a 667pt iPhone SE. Both screens are
      // SingleChildScrollViews, so scrolling to it is what a real thumb does.
      // Without this the test fails as "still on /register", which reads as a
      // broken link rather than an unscrolled one.
      final signInLink = find.textContaining('Already have an account');
      await tester.ensureVisible(signInLink);
      await tester.pump();
      await tester.tap(signInLink);
      await settle(tester);
      expect(h.path, AppRoutes.login);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('both auth screens offer the Google path', (tester) async {
      // Google is not a convenience here, it is the only path that reaches a
      // signed-in state: the backend 403s an unverified email/password token
      // and this app sends no verification mail. If either screen loses this
      // button, that screen becomes a dead end.
      final h = await pumpShell(tester, loggedIn: false);

      await tapTab(tester, LucideIcons.user);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await settle(tester);
      expect(h.path, AppRoutes.login);
      expect(find.text('Continue with Google'), findsOneWidget);

      await tester.tap(find.textContaining("Don't have an account"));
      await settle(tester);
      expect(h.path, AppRoutes.register);
      expect(find.text('Continue with Google'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('Settings survived losing the Home FAB', () {
    testWidgets('Settings is reachable from the Profile tab', (tester) async {
      final h = await pumpShell(tester, loggedIn: false);

      await tapTab(tester, LucideIcons.user);
      await tester.tap(find.byIcon(LucideIcons.settings));
      await settle(tester);

      // The Home FAB used to be the ONLY way to open Settings; the shell's
      // Identify FAB replaced it, so Profile has to carry it now.
      expect(h.path, AppRoutes.settings);

      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('the blog is reachable from Home (todo 385)', () {
    testWidgets('Home -> All posts -> a post, keeping the nav bar and a '
        'way back', (tester) async {
      final h = await pumpShell(tester, loggedIn: false);

      final card = find.text('All posts');
      await tester.ensureVisible(card);
      await tester.pump();
      await tester.tap(card);
      await settle(tester);

      expect(h.path, AppRoutes.blog);
      expect(find.byType(BlogListScreen), findsOneWidget);
      // Nested under the Home tab, not a tab of its own: the bar stays.
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(h.router.canPop(), isTrue);

      await tester.tap(find.text('Post 1'));
      await settle(tester);

      expect(h.path, '${AppRoutes.blog}/post-1');
      expect(find.byType(BlogPostScreen), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('Back from a post returns to the list, still under Home '
        '(todo 460)', (tester) async {
      final h = await pumpShell(tester, loggedIn: false);
      final card = find.text('All posts');
      await tester.ensureVisible(card);
      await tester.pump();
      await tester.tap(card);
      await settle(tester);
      await tester.tap(find.text('Post 1'));
      await settle(tester);
      expect(h.path, '${AppRoutes.blog}/post-1');

      await tester.tap(find.byType(BackButton));
      await settle(tester);

      expect(h.path, AppRoutes.blog);
      expect(find.byType(BlogListScreen), findsOneWidget);
      expect(find.byType(BlogPostScreen), findsNothing);
      expect(find.byType(NavigationBar), findsOneWidget);
      // The list's own app bar names the blog.
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Plant Journal'),
        ),
        findsOneWidget,
      );

      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('The health check is reachable from Home (todo 444)', () {
    Future<void> tapDiagnoseCard(WidgetTester tester) async {
      final card = find.byKey(HomePage.checkPlantKey);
      await tester.ensureVisible(card);
      await tester.pump();
      await tester.tap(card);
      await settle(tester);
    }

    testWidgets(
      'signed in, the Home button opens the camera in diagnose mode',
      (tester) async {
        final h = await pumpShell(tester, loggedIn: true);
        await tapDiagnoseCard(tester);

        expect(h.path, AppRoutes.camera);
        expect(find.byType(ScanScreen), findsOneWidget);
        expect(h.router.canPop(), isTrue);

        await tester.pump(const Duration(seconds: 4));
      },
    );

    testWidgets('signed out, the Home button goes to sign-in (the API is '
        'IsAuthenticated)', (tester) async {
      final h = await pumpShell(tester, loggedIn: false);
      await tapDiagnoseCard(tester);

      expect(h.path, AppRoutes.login);
      expect(find.byType(ScanScreen), findsNothing);

      await tester.pump(const Duration(seconds: 4));
    });
  });

  testWidgets('the centre button reads Check a plant with a stethoscope', (
    tester,
  ) async {
    // Signed out: no onboarding fetch retrying behind the Home tab.
    await pumpShell(tester, loggedIn: false);
    // Home hides the Identify FAB (its own check row does that job), so
    // start from a tab that shows it.
    await tapTab(tester, LucideIcons.messagesSquare);

    final fab = tester.widget<FloatingActionButton>(
      find.byKey(MainShell.identifyFabKey),
    );
    expect(fab.tooltip, 'Check a plant');
    expect((fab.child! as Icon).icon, LucideIcons.stethoscope);

    await tester.pump(const Duration(seconds: 4));
  });

  group('the Identify FAB does not sit on the nav bar', () {
    // The FAB is a fixed 56px and each destination cell is width/4, so the
    // NARROWER the phone the more of its neighbours a centred FAB covered.
    // 320pt is the narrowest width iOS ships. Under the original
    // `centerDocked`, these failed by 11.3px at 390pt and 20px at 320pt, on
    // two of the four tabs. The FAB is now at `endFloat`; this keeps it off
    // the last tab's pill too.
    //
    // Geometry only, no text: the M3 selection pill is a fixed 64x32, so this
    // assertion is font-independent. That matters, because flutter_test's
    // default font is MONOSPACE at 12.25px per character and inflates every
    // label -- measuring anything text-shaped here without first loading the
    // real body face via FontLoader produces confident, wrong numbers.
    for (final width in <double>[320.0, 390.0, 428.0]) {
      testWidgets('the Identify FAB never covers a tab selection indicator '
          '@${width.toInt()}pt', (tester) async {
        tester.view.physicalSize = Size(width, 844) * 3;
        tester.view.devicePixelRatio = 3.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await pumpShell(tester, loggedIn: false);
        // Home hides the Identify FAB (its own check row does that job), so
        // start from a tab that shows it.
        await tapTab(tester, LucideIcons.messagesSquare);

        final fab = tester.getRect(find.byKey(MainShell.identifyFabKey));
        final indicators = find.byType(NavigationIndicator);
        // A missing indicator would make the loop below vacuously pass.
        expect(indicators, findsNWidgets(MainShell.destinations.length));

        for (var i = 0; i < MainShell.destinations.length; i++) {
          expect(
            tester.getRect(indicators.at(i)).overlaps(fab),
            isFalse,
            reason:
                'at ${width.toInt()}pt the Identify FAB covers part of the '
                '"${MainShell.destinations[i].label}" tab selection '
                'indicator, so that tab looks clipped when selected',
          );
        }

        await tester.pump(const Duration(seconds: 4));
      });
    }
  });

  group('one floating button per screen (owner decision 2026-10-18)', () {
    testWidgets('Home hides the Identify FAB; Forum shows it', (tester) async {
      final h = await pumpShell(tester, loggedIn: false);
      expect(h.path, AppRoutes.home);
      expect(find.byKey(MainShell.identifyFabKey), findsNothing);
      // Home's own row is the way to a check.
      expect(find.byKey(HomePage.checkPlantKey), findsOneWidget);

      await tapTab(tester, LucideIcons.messagesSquare);
      expect(find.byKey(MainShell.identifyFabKey), findsOneWidget);

      await tapTab(tester, LucideIcons.house);
      expect(find.byKey(MainShell.identifyFabKey), findsNothing);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('no_shell_button_on_events', (tester) async {
      final h = await pumpShell(tester, loggedIn: false);
      await tapTab(tester, LucideIcons.messagesSquare);
      expect(find.byKey(MainShell.identifyFabKey), findsOneWidget);

      // The list and a pushed event, from its own tab and from the forum's.
      unawaited(h.router.push(eventPath('plant-swap-ab12cd')));
      await settle(tester);
      expect(find.byType(EventScreen), findsOneWidget);
      expect(find.byKey(MainShell.identifyFabKey), findsNothing);
      expect(
        MainShell.fabClearanceOf(tester.element(find.byType(EventScreen))),
        EdgeInsets.zero,
      );
      h.router.pop();
      await settle(tester);
      expect(find.byKey(MainShell.identifyFabKey), findsOneWidget);

      await tapTab(tester, LucideIcons.calendarDays);
      expect(find.byKey(MainShell.identifyFabKey), findsNothing);
      unawaited(h.router.push(eventPath('plant-swap-ab12cd')));
      await settle(tester);
      expect(find.byType(EventScreen), findsOneWidget);
      expect(find.byKey(MainShell.identifyFabKey), findsNothing);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('the shell shows an IdentifyFab, which opens the camera', (
      tester,
    ) async {
      final h = await pumpShell(tester, loggedIn: true);
      h.router.go(AppRoutes.forum);
      await settle(tester);
      final fab = tester.widget<IdentifyFab>(find.byType(IdentifyFab));
      expect(fab.heroTag, 'shellIdentifyFab');
      await tester.tap(find.byType(IdentifyFab));
      await settle(tester);
      expect(h.path, AppRoutes.camera);

      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('the Identify FAB sits bottom-right', (tester) async {
      tester.view.physicalSize = const Size(375, 812) * 3;
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await pumpShell(tester, loggedIn: false);
      // Home hides the Identify FAB (its own check row does that job), so
      // start from a tab that shows it.
      await tapTab(tester, LucideIcons.messagesSquare);

      final fab = tester.getRect(find.byKey(MainShell.identifyFabKey));
      expect(fab.center.dx, greaterThan(375 * 0.75));
      expect(
        fab.bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(NavigationBar)).top),
      );

      await tester.pump(const Duration(seconds: 4));
    });

    test(
      'the corner belongs to screens with their own action or a composer',
      () {
        for (final path in <String>[
          '/forum/boards/general',
          '/forum/topics/42',
          '/forum/compose',
          '${AppRoutes.forumMessages}/alice',
          AppRoutes.forumNewGroup,
          '${AppRoutes.forumGroups}/7',
          // Home's own "Something look off?" row is its way to a check.
          AppRoutes.home,
          AppRoutes.events,
          eventPath('plant-swap-ab12cd'),
        ]) {
          expect(MainShell.ownsPrimaryAction(path), isTrue, reason: path);
        }
        for (final path in <String>[
          AppRoutes.collection,
          AppRoutes.forum,
          AppRoutes.profile,
          AppRoutes.care,
          AppRoutes.blog,
          '${AppRoutes.blog}/post-1',
          AppRoutes.forumMessages,
          AppRoutes.forumNotifications,
          AppRoutes.forumBookmarks,
          '/forum/search',
          '/forum/users/alice',
        ]) {
          expect(MainShell.ownsPrimaryAction(path), isFalse, reason: path);
        }
      },
    );

    // Driven through the real router, so this also proves the shell builder
    // sees NESTED locations: if `state.uri.path` were shell-scoped, the FAB
    // would stay up here and two FABs would share the corner.
    for (final width in <double>[320.0, 375.0]) {
      for (final path in <String>['/forum/boards/general']) {
        testWidgets('$path shows only its own FAB @${width.toInt()}pt', (
          tester,
        ) async {
          tester.view.physicalSize = Size(width, 812) * 3;
          tester.view.devicePixelRatio = 3.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final h = await pumpShell(tester, loggedIn: true);
          h.router.go(path);
          await settle(tester);

          expect(h.path, path);
          expect(find.byKey(MainShell.identifyFabKey), findsNothing);
          expect(find.byType(FloatingActionButton), findsOneWidget);

          // Back on a tab root the camera returns.
          h.router.go(AppRoutes.forum);
          await settle(tester);
          expect(find.byKey(MainShell.identifyFabKey), findsOneWidget);

          await tester.pump(const Duration(seconds: 4));
        });
      }
    }

    // Screens reach these routes with `push`, not `go` (forum_screen.dart,
    // forum_topics_screen.dart), and a push leaves the router's `uri` on the
    // underlying location -- see [GoRouterHarness.path]. Drive it that way.
    for (final path in <String>['/forum/boards/general', '/forum/topics/1']) {
      testWidgets('a PUSHED $path also hides the Identify FAB', (tester) async {
        final h = await pumpShell(tester, loggedIn: true);
        // From Forum: signed in, Home fetches unfaked onboarding progress
        // and leaves a timer pending.
        h.router.go(AppRoutes.forum);
        await settle(tester);
        expect(find.byKey(MainShell.identifyFabKey), findsOneWidget);

        unawaited(h.router.push(path));
        await settle(tester);

        expect(h.path, path);
        expect(find.byKey(MainShell.identifyFabKey), findsNothing);

        h.router.pop();
        await settle(tester);
        expect(find.byKey(MainShell.identifyFabKey), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
      });
    }

    // Garden's "Add plant" FAB needs the corner. It is not in the shell's
    // list because it covers the shell; were it ever moved back into a
    // branch, two FABs would share the corner and this fails.
    testWidgets('a pushed /garden covers the shell and its Identify FAB', (
      tester,
    ) async {
      final h = await pumpShell(
        tester,
        loggedIn: true,
        extraOverrides: [gardenApiProvider.overrideWithValue(FakeGardenApi())],
      );
      h.router.go(AppRoutes.forum);
      await settle(tester);
      expect(find.byKey(MainShell.identifyFabKey), findsOneWidget);

      unawaited(h.router.push(AppRoutes.garden));
      await settle(tester);

      expect(find.byType(GardenScreen), findsOneWidget);
      expect(find.byKey(MainShell.identifyFabKey), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);

      h.router.pop();
      await settle(tester);
      expect(find.byKey(MainShell.identifyFabKey), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    // /garden and /my-plants/:uuid are both on the root navigator: a push
    // from the plant page must land ON TOP of it, and Back must return to
    // the plant.
    testWidgets('a plant\'s menu opens Garden above the plant page', (
      tester,
    ) async {
      final firestore = FakeFirebaseFirestore();
      await firestore
          .collection('users')
          .doc(uid)
          .collection('my_plants')
          .doc(monsteraId)
          .set(mirrorDoc(photoUrl: null));
      final h = await pumpShell(
        tester,
        loggedIn: true,
        extraOverrides: [
          currentUserIdProvider.overrideWithValue(uid),
          firebaseFirestoreProvider.overrideWithValue(firestore),
          gardenApiProvider.overrideWithValue(FakeGardenApi()),
        ],
      );
      h.router.go(AppRoutes.forum);
      await settle(tester);
      unawaited(h.router.push(myPlantPath(monsteraId)));
      await settle(tester);
      expect(find.byType(PlantScreen), findsOneWidget);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Other care tasks'));
      await settle(tester);

      final garden = find.byType(GardenScreen);
      expect(garden, findsOneWidget);
      expect(
        tester.getRect(garden),
        isNot(Rect.zero),
        reason: 'Garden is built and laid out',
      );
      expect(
        find.descendant(
          of: find.byType(GardenScreen),
          matching: find.text('Other care tasks'),
        ),
        findsOneWidget,
      );
      // On top: the plant page below it is hidden from hit testing/painting.
      expect(find.byType(PlantScreen), findsNothing);

      h.router.pop();
      await settle(tester);
      expect(find.byType(PlantScreen), findsOneWidget);
      expect(find.byType(GardenScreen), findsNothing);
    });

    // The user-reported bug: the FAB hid the last row of every list. Scroll
    // each tab to its end and check no visible text is under the FAB.
    for (final size in <Size>[const Size(320, 640), const Size(375, 812)]) {
      // Home and Events are left out: they hide the Identify FAB, so nothing
      // there can sit under it.
      for (final d in MainShell.destinations.where(
        (d) => !MainShell.ownsPrimaryAction(d.route),
      )) {
        final tab = d.icon;
        testWidgets(
          'scrolled to the end, no text on the ${d.label} tab sits under '
          'the Identify FAB @${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size * 3;
            tester.view.devicePixelRatio = 3.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            // Signed in only where it changes what renders: Profile's settings.
            // Signed in, Home fetches onboarding progress, which is unfaked.
            await pumpShell(tester, loggedIn: d.route == AppRoutes.profile);
            await tapTab(tester, tab);

            // Offstage branches are skipped by default, so this is the tab on
            // screen.
            final barTop = tester.getRect(find.byType(NavigationBar)).top;
            var lowestViewport = 0.0;
            for (final e in find.byType(Scrollable).evaluate()) {
              final state = (e as StatefulElement).state as ScrollableState;
              if (state.position.axis != Axis.vertical) continue;
              final box = state.context.findRenderObject()! as RenderBox;
              final bottom = box
                  .localToGlobal(box.size.bottomLeft(Offset.zero))
                  .dy;
              if (bottom > lowestViewport) lowestViewport = bottom;
              state.position.jumpTo(state.position.maxScrollExtent);
            }
            await tester.pump();

            // The other half of the bug: clearance applied OUTSIDE the scroll
            // view (a MediaQuery inset that a SafeArea consumes) shrinks the
            // viewport and clips every list in a dead band above the bar.
            // The list must reach the bar and scroll beneath the FAB.
            // Signed out, My Plants is a sign-in prompt with no scroll view.
            if (d.route != AppRoutes.collection) {
              expect(
                lowestViewport,
                moreOrLessEquals(barTop, epsilon: 1),
                reason:
                    'the ${d.label} tab\'s scroll view ends at $lowestViewport, '
                    'short of the nav bar at $barTop',
              );
            }

            final fabFinder = find.byKey(MainShell.identifyFabKey);
            final fab = tester.getRect(fabFinder);
            final viewport = Offset.zero & size;
            // NOT hitTestable(): text under the FAB is exactly what the FAB
            // blocks from hit tests, so that filter would hide the bug.
            final texts = find
                .byType(RichText)
                .evaluate()
                .where(
                  (e) => find
                      .descendant(
                        of: fabFinder,
                        matching: find.byWidget(e.widget),
                      )
                      .evaluate()
                      .isEmpty,
                );
            expect(texts, isNotEmpty);
            for (final e in texts) {
              final rect = tester.getRect(find.byWidget(e.widget));
              if (!viewport.overlaps(rect)) continue;
              expect(
                rect.overlaps(fab),
                isFalse,
                reason:
                    'text "${(e.widget as RichText).text.toPlainText()}" at '
                    '$rect is under the Identify FAB at $fab',
              );
            }

            await tester.pump(const Duration(seconds: 4));
          },
        );
      }
    }
  });
}

/// Thin holder so assertions read as `h.path` rather than a four-property chain.
class GoRouterHarness {
  GoRouterHarness(this.router);

  final GoRouter router;

  /// Where the user actually is -- including a route reached by `push`.
  ///
  /// NOT `currentConfiguration.uri.path`, which the rest of test/routing uses.
  /// That reports only the underlying LOCATION: after
  /// `go('/forum')` then `push('/login')` it still reads `/forum`, while the
  /// login screen is on screen and `canPop()` is true. Verified directly
  /// against go_router 17.2.3 rather than assumed. Asserting on `uri.path`
  /// here would have silently passed every push test for the wrong reason --
  /// or, as it did first time round, failed one that was actually working.
  String get path =>
      router.routerDelegate.currentConfiguration.last.matchedLocation;
}
