import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/auth/login_screen.dart';
import 'package:plant_community_mobile/features/auth/register_screen.dart';
import 'package:plant_community_mobile/features/auth/return_address.dart';
import 'package:plant_community_mobile/features/auth/verify_email_screen.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/screens/event_screen.dart';
import 'package:plant_community_mobile/features/events/screens/events_screen.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/events/widgets/event_card.dart';
import 'package:plant_community_mobile/features/events/widgets/other_dates.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';
import 'package:plant_community_mobile/features/forum/forum_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_thread_screen.dart';
import 'package:plant_community_mobile/features/forum/screens/forum_unlock_screen.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/forum/services/forum_sync_store.dart';
import 'package:plant_community_mobile/features/profile/profile_screen.dart';
import 'package:plant_community_mobile/main.dart' show MyApp;
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';
import 'package:plant_community_mobile/shared/widgets/clay_button.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../features/events/support/event_builders.dart';
import '../features/events/support/fake_events_api.dart';
import '../features/forum/support/forum_test_support.dart';

const _settle = Duration(milliseconds: 400);

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(_settle);
}

/// Signing in must actually LEAVE the sign-in screen.
///
/// Reported against TestFlight build 7: "it logged me in, but I had to tap the
/// back arrow to find out I was logged in. The UI did not move after logging in
/// with google so I was unsure."
///
/// Two plausible-looking mechanisms do NOT work here, which is why these drive
/// the real router instead of asserting on a widget tree:
///
///  * the redirect never sees `/login`. It matches on `state.uri.path`, and a
///    PUSHED auth screen leaves the location at `/profile` — verified by
///    instrumenting the production redirect: on the auth-change refresh,
///    `uri.path`, `matchedLocation` and `fullPath` were all `/profile`.
///  * `context.pop()` reports `canPop() == true` and then changes nothing,
///    because the auth flip's refresh re-parses first.
void main() {
  Future<(GoRouter, FakeAuthService)> pumpTo(
    WidgetTester tester,
    String route, {
    bool viaPushFromProfile = true,
    FakeAuthService? auth,
    FakeForumApi? forum,
    bool inApp = false,
    FakeEventsApi? events,
  }) async {
    final fake = auth ?? FakeAuthService(loggedIn: false);
    final container = ProviderContainer(
      overrides: [
        authServiceProvider.overrideWith(() => fake),
        forumApiProvider.overrideWithValue(forum ?? FakeForumApi()),
        eventsTestOverride(
          events ??
              (FakeEventsApi()
                ..detailResult = anEvent(
                  slug: 'plant-swap-ab12cd',
                  upcoming: [aDate(1), aDate(2), aDate(3)],
                )),
        ),
        // The plugin never answers in a test.
        viewerZoneProvider.overrideWith((ref) async => 'America/Edmonton'),
        forumSyncStoreProvider.overrideWithValue(InMemoryForumSyncStore()),
        userProfileServiceProvider.overrideWith(
          () => FakeUserProfileService(username: 'tester'),
        ),
      ],
    );
    addTearDown(container.dispose);
    container.listen(appRouterProvider, (_, _) {});
    final router = container.read(appRouterProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        // MyApp holds the consent sheet; the rest needs only the router.
        child: inApp ? const MyApp() : MaterialApp.router(routerConfig: router),
      ),
    );

    if (viaPushFromProfile) {
      // The real path a user takes, not a synthetic deep link.
      router.go(AppRoutes.home);
      await settle(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.byIcon(LucideIcons.user),
        ),
      );
      await settle(tester);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await settle(tester);
      if (route == AppRoutes.register) {
        await tester.tap(find.textContaining("Don't have an account"));
        await settle(tester);
      }
    } else {
      router.go(route);
      await settle(tester);
    }
    return (router, fake);
  }

  testWidgets('Google sign-in leaves the sign-in screen', (tester) async {
    final (router, _) = await pumpTo(tester, AppRoutes.login);
    expect(find.byType(LoginScreen), findsOneWidget);
    // The push is what breaks the redirect; assert the shape the bug needs.
    expect(router.routerDelegate.currentConfiguration.uri.path, '/profile');

    await tester.tap(find.text('Continue with Google'));
    await settle(tester);

    expect(
      find.byType(LoginScreen),
      findsNothing,
      reason: 'signed in, but still looking at the sign-in form',
    );
    // Back where they started, now signed in — not dumped somewhere else.
    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('Google sign-in leaves the register screen too', (tester) async {
    await pumpTo(tester, AppRoutes.register);
    expect(find.byType(RegisterScreen), findsOneWidget);

    // Sign-up consent gates the button on this screen.
    await tester.ensureVisible(find.byType(Checkbox));
    await tester.tap(find.byType(Checkbox));
    await settle(tester);
    await tester.ensureVisible(find.text('Continue with Google'));
    await tester.tap(find.text('Continue with Google'));
    await settle(tester);

    expect(find.byType(RegisterScreen), findsNothing);
    expect(find.byType(ProfileScreen), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('arriving by redirect (not push) lands on the Profile tab', (
    tester,
  ) async {
    // Here the location really IS /login, so there is nothing to return to.
    final (router, _) = await pumpTo(
      tester,
      AppRoutes.login,
      viaPushFromProfile: false,
    );
    expect(router.routerDelegate.currentConfiguration.uri.path, '/login');

    await tester.tap(find.text('Continue with Google'));
    // TWO transitions chain here, unlike the pushed cases: the redirect moves
    // /login -> /home, and the dismissal runs too. One `settle` lands mid-flight
    // and reports "LoginScreen still present", which reads as a broken fix when
    // the truth is "not yet" -- the same false negative `_settle` guards against
    // in navigation_shell_test.dart.
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(LoginScreen), findsNothing);
    // Profile, not home: someone who just signed in is there to BE signed in.
    // Build 8 landed on Home here and the owner asked for Profile.
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      AppRoutes.profile,
    );
    expect(find.byType(ProfileScreen), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
  });

  group('signing in returns to where you were', () {
    const slug = 'plant-swap-ab12cd';
    final event = eventPath(slug, date: 'd2');

    Future<void> press(WidgetTester tester, Finder button) async {
      await tester.ensureVisible(button);
      await tester.tap(button);
      await settle(tester);
    }

    Future<void> signInWithGoogle(WidgetTester tester) async {
      await press(tester, find.text('Continue with Google'));
      await settle(tester);
    }

    Future<void> back(WidgetTester tester) async {
      await tester.tap(find.byType(BackButton));
      await settle(tester);
    }

    /// From [start], the event opened the way the app opens one.
    Future<(GoRouter, FakeAuthService)> openEvent(
      WidgetTester tester, {
      String start = AppRoutes.events,
      FakeAuthService? auth,
      bool inApp = false,
    }) async {
      final opened = await pumpTo(
        tester,
        start,
        viaPushFromProfile: false,
        auth: auth,
        inApp: inApp,
      );
      unawaited(opened.$1.push(event));
      await settle(tester);
      return opened;
    }

    /// By pressing [button], the event page's unless given.
    Future<void> openSignIn(WidgetTester tester, {Finder? button}) async {
      await press(tester, button ?? find.text('Attending'));
      expect(find.byType(LoginScreen), findsOneWidget);
    }

    void expectTheEventAndItsDate(WidgetTester tester, {String date = 'd2'}) {
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.byType(RegisterScreen), findsNothing);
      final shown = tester.widget<EventScreen>(find.byType(EventScreen));
      expect(shown.slug, slug);
      expect(shown.date, date);
    }

    Future<void> expectBackLeadsTo(
      WidgetTester tester,
      Type screen, {
      bool systemBack = false,
    }) async {
      if (systemBack) {
        expect(await tester.binding.handlePopRoute(), isTrue);
        await settle(tester);
      } else {
        await back(tester);
      }
      expect(find.byType(screen), findsOneWidget);
      expect(find.byType(EventScreen), findsNothing);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.byType(RegisterScreen), findsNothing);
      expect(find.byType(BackButton), findsNothing);
      await tester.pump(const Duration(seconds: 4));
    }

    Future<void> fillRegister(WidgetTester tester) async {
      Future<void> type(String label, String text) =>
          tester.enterText(find.widgetWithText(TextFormField, label), text);
      await type('Display name', 'Ada');
      await type('Email', 'ada@example.com');
      await type('Password', 'secret1secret1');
      await type('Confirm password', 'secret1secret1');
      await press(tester, find.byType(Checkbox));
      await press(tester, find.widgetWithText(FilledButton, 'Create account'));
    }

    Future<void> fillSignIn(WidgetTester tester) async {
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Email'),
        'ada@example.com',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Password'),
        'secret1',
      );
      await press(tester, find.widgetWithText(FilledButton, 'Sign in'));
      await settle(tester);
    }

    group('sign_in_from_an_event_returns_to_it_and_its_date', () {
      testWidgets('opened from the list', (tester) async {
        await openEvent(tester);
        await openSignIn(tester);
        await signInWithGoogle(tester);

        expectTheEventAndItsDate(tester);
        await expectBackLeadsTo(tester, EventsScreen);
      });

      testWidgets('opened from a pushed forum thread', (tester) async {
        final (router, _) = await pumpTo(
          tester,
          AppRoutes.forum,
          viaPushFromProfile: false,
        );
        unawaited(router.push('/forum/topics/1'));
        await settle(tester);
        unawaited(router.push(event));
        await settle(tester);
        await openSignIn(tester);
        await signInWithGoogle(tester);

        expectTheEventAndItsDate(tester);
        await expectBackLeadsTo(tester, ForumScreen, systemBack: true);
      });

      testWidgets('with register instead of login', (tester) async {
        await openEvent(tester);
        await openSignIn(tester);
        await press(tester, find.textContaining("Don't have an account"));
        expect(find.byType(RegisterScreen), findsOneWidget);
        await press(tester, find.byType(Checkbox));
        await signInWithGoogle(tester);

        expectTheEventAndItsDate(tester);
        await expectBackLeadsTo(tester, EventsScreen);
      });

      testWidgets('with register, then back to login', (tester) async {
        await openEvent(tester);
        await openSignIn(tester);
        await press(tester, find.textContaining("Don't have an account"));
        await press(tester, find.textContaining('Already have an account'));
        expect(find.byType(LoginScreen), findsOneWidget);
        await signInWithGoogle(tester);

        expectTheEventAndItsDate(tester);
        await expectBackLeadsTo(tester, EventsScreen);
      });

      testWidgets('with Apple', (tester) async {
        final (_, auth) = await openEvent(tester);
        await openSignIn(tester);
        await press(tester, find.text(AppleSignInButton.label));
        await settle(tester);

        expect(auth.appleSignInCalls, 1);
        expectTheEventAndItsDate(tester);
        await expectBackLeadsTo(tester, EventsScreen);
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

      testWidgets('with email, the account arriving after the screen left', (
        tester,
      ) async {
        // As in the app: the call returns first, the server's answer later.
        final (_, auth) = await openEvent(tester, auth: _EmailAuth());
        await openSignIn(tester);
        await fillSignIn(tester);
        expectTheEventAndItsDate(tester);

        auth.setAuth(const AuthState(jwtToken: 'test-jwt'));
        await settle(tester);
        expectTheEventAndItsDate(tester);
        await expectBackLeadsTo(tester, EventsScreen);
      });

      testWidgets('with register, then verifying the email', (tester) async {
        await openEvent(tester, auth: _EmailAuth(verified: false));
        await openSignIn(tester);
        await press(tester, find.textContaining("Don't have an account"));
        await fillRegister(tester);
        expect(find.byType(VerifyEmailPanel), findsOneWidget);

        await press(tester, find.text("I've verified"));
        await settle(tester);
        expectTheEventAndItsDate(tester);
        await expectBackLeadsTo(tester, EventsScreen);
      });

      for (final policyUpdate in [false, true]) {
        final name = policyUpdate ? 'a policy update' : 'consent';
        testWidgets('with $name asked for on the way', (tester) async {
          final auth = _ConsentAuth(policyUpdate: policyUpdate);
          await openEvent(tester, auth: auth, inApp: true);
          await openSignIn(tester);
          await signInWithGoogle(tester);
          final title = policyUpdate
              ? 'Our policies have changed'
              : 'One more step';
          expect(find.text(title), findsOneWidget);

          await press(
            tester,
            find.descendant(
              of: find.byType(BottomSheet),
              matching: find.byType(Checkbox),
            ),
          );
          await press(tester, find.widgetWithText(FilledButton, 'Continue'));
          await settle(tester);

          expect(auth.acceptTermsCalls, 1);
          expect(auth.declineTermsCalls, 0);
          expect(find.text(title), findsNothing);
          expectTheEventAndItsDate(tester);
          await expectBackLeadsTo(tester, EventsScreen);
        });
      }

      for (final (name, start) in [
        ('opened from the list', AppRoutes.events),
        ('opened from the forum', AppRoutes.forum),
        // Not pushed: the event is the location itself.
        ('being the location', null),
      ]) {
        testWidgets('after another date was chosen, $name', (tester) async {
          if (start == null) {
            await pumpTo(tester, event, viaPushFromProfile: false);
          } else {
            await openEvent(tester, start: start);
          }
          final page = tester.state(find.byType(EventScreen));
          await press(
            tester,
            find.descendant(
              of: find.byType(OtherDates),
              matching: find.text('0 attending').last,
            ),
          );
          expectTheEventAndItsDate(tester, date: 'd3');
          expect(tester.state(find.byType(EventScreen)), same(page));

          await openSignIn(tester);
          await signInWithGoogle(tester);
          expectTheEventAndItsDate(tester, date: 'd3');
          await expectBackLeadsTo(
            tester,
            start == AppRoutes.forum ? ForumScreen : EventsScreen,
            systemBack: start == AppRoutes.forum,
          );
        });
      }

      testWidgets('and is not stacked on itself', (tester) async {
        // The event is the location itself here, not a page pushed on one.
        final (router, _) = await pumpTo(
          tester,
          event,
          viaPushFromProfile: false,
        );
        await openSignIn(tester);
        await signInWithGoogle(tester);

        expectTheEventAndItsDate(tester);
        expect(
          router.routerDelegate.currentConfiguration.uri.path,
          '/events/$slug',
        );
        await expectBackLeadsTo(tester, EventsScreen);
      });
    });

    testWidgets('and the reply then given shows on the list, until sign-out', (
      tester,
    ) async {
      final events = FakeEventsApi()
        ..listResult = CursorPage(items: [aCard(2, slug: slug)])
        ..detailResult = anEvent(slug: slug, upcoming: [aDate(2), aDate(3)])
        ..replyResult = (attendingCount: 1, myReply: Reply.attending);
      final (_, auth) = await pumpTo(
        tester,
        AppRoutes.events,
        viaPushFromProfile: false,
        events: events,
      );
      final onCard = find.descendant(
        of: find.byType(EventCard),
        matching: find.text('Attending'),
      );
      await press(tester, find.byType(EventCard));
      await openSignIn(tester);
      await signInWithGoogle(tester);
      expectTheEventAndItsDate(tester);
      // It was not sent for them.
      expect(events.callsTo('reply'), isEmpty);

      await press(tester, find.text('Attending'));
      expect(events.callsTo('reply').single.args, [
        slug,
        'd2',
        Reply.attending,
      ]);
      expect(find.text('You’re attending'), findsOneWidget);
      await back(tester);
      expect(find.byType(EventsScreen), findsOneWidget);
      expect(onCard, findsOneWidget);
      expect(find.text('1 attending'), findsOneWidget);

      auth.setAuth(const AuthState());
      await settle(tester);
      expect(find.byType(EventCard), findsOneWidget);
      expect(onCard, findsNothing);
      expect(find.text('1 attending'), findsNothing);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('leaving sign-in goes back to the event', (tester) async {
      await openEvent(tester);
      await openSignIn(tester);
      await back(tester);

      expectTheEventAndItsDate(tester);
      await expectBackLeadsTo(tester, EventsScreen);
    });

    testWidgets('sign_in_from_a_thread_returns_to_the_thread', (tester) async {
      final (router, _) = await pumpTo(
        tester,
        AppRoutes.forum,
        viaPushFromProfile: false,
        forum: FakeForumApi()..topicDetail = topicDetail(),
      );
      unawaited(router.push('/forum/topics/7?postId=3'));
      await settle(tester);
      await press(tester, find.text('Sign in to reply'));
      await signInWithGoogle(tester);

      final thread = tester.widget<ForumThreadScreen>(
        find.byType(ForumThreadScreen),
      );
      expect(thread.topicId, 7);
      expect(thread.highlightPostId, 3);
      await back(tester);
      expect(find.byType(ForumScreen), findsOneWidget);
      expect(find.byType(LoginScreen), findsNothing);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('sign_in_from_a_locked_forum_returns_to_its_unlock', (
      tester,
    ) async {
      final (router, _) = await pumpTo(
        tester,
        AppRoutes.forum,
        viaPushFromProfile: false,
      );
      unawaited(router.push('/forum/boards/rare-aroids/unlock'));
      await settle(tester);
      await openSignIn(
        tester,
        button: find.widgetWithText(ClayButton, 'Sign in'),
      );
      await signInWithGoogle(tester);

      expect(find.byType(LoginScreen), findsNothing);
      final unlock = tester.widget<ForumUnlockScreen>(
        find.byType(ForumUnlockScreen),
      );
      expect(unlock.boardSlug, 'rare-aroids');
      expect(find.widgetWithText(TextField, 'Password'), findsOneWidget);
      await back(tester);
      expect(find.byType(ForumScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a members-only from does not reopen sign-in while the '
        'account is on its way', (tester) async {
      final (router, auth) = await pumpTo(
        tester,
        AppRoutes.events,
        viaPushFromProfile: false,
        auth: _EmailAuth(),
      );
      unawaited(
        router.push(
          signInLocation(AppRoutes.login, from: AppRoutes.forumMessages),
        ),
      );
      await settle(tester);
      await fillSignIn(tester);
      expect(find.byType(LoginScreen), findsNothing);

      auth.setAuth(const AuthState(jwtToken: 'test-jwt'));
      await settle(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.byType(EventsScreen), findsOneWidget);
      expect(router.canPop(), isFalse);
      await tester.pump(const Duration(seconds: 4));
    });

    group('a_from_that_is_not_a_page_is_ignored', () {
      for (final from in [
        'https://x.test',
        '//x.test',
        '/login',
        '/no-such-page',
        '/events/a/b/c',
      ]) {
        testWidgets(from, (tester) async {
          final (router, _) = await pumpTo(
            tester,
            AppRoutes.events,
            viaPushFromProfile: false,
          );
          unawaited(router.push(signInLocation(AppRoutes.login, from: from)));
          await settle(tester);
          await signInWithGoogle(tester);

          expect(find.byType(EventsScreen), findsOneWidget);
          expect(find.byType(LoginScreen), findsNothing);
          final matches = router.routerDelegate.currentConfiguration;
          expect(matches.last.matchedLocation, AppRoutes.events);
          expect(router.canPop(), isFalse);
          await tester.pump(const Duration(seconds: 4));
        });
      }
    });

    test('safeReturnAddress keeps pages of the app', () {
      for (final from in [
        '/events',
        event,
        '/forum/topics/7?postId=3',
        '/events/x?q=a%20b',
        '/login-help',
      ]) {
        expect(safeReturnAddress(from), from, reason: from);
      }
    });

    test('safeReturnAddress refuses everything else', () {
      for (final from in [
        null,
        '',
        'events',
        'https://x.test',
        'javascript:alert(1)',
        '//x.test',
        '/%2Fx.test',
        r'/\x.test',
        '/%5Cx.test',
        '/events\n',
        '/events%0A',
        '/events%00',
        '/events%C2%85',
        '/events%ZZ',
        '/events%FF',
        '/login',
        '/login/',
        '/login?from=%2Fevents',
        '/login#top',
        '/%6Cogin',
        '/events/../login',
        '/events/%2E%2E/login',
        '/register',
        '/register?x=1',
        '/events/..//login',
        '/events/..//x.test',
        '/camera',
        '/camera/',
        '/forum/messages',
        '/forum/messages/ada?x=1',
        '/events/../forum/messages',
        '/my-plants/abc',
      ]) {
        expect(safeReturnAddress(from), isNull, reason: '$from');
      }
    });
  });
}

/// Email sign-in and sign-up. Not [verified], both ask for that first.
class _EmailAuth extends FakeAuthService {
  _EmailAuth({this.verified = true}) : super(loggedIn: false);

  final bool verified;

  AuthState get _waiting =>
      AuthState(firebaseUser: _User(), emailVerificationRequired: !verified);

  @override
  Future<bool> signInWithEmailPassword(String email, String password) async {
    state = _waiting;
    return !verified;
  }

  @override
  Future<bool> registerWithEmailPassword({
    required String email,
    required String password,
    required String displayName,
  }) async {
    state = _waiting;
    return !verified;
  }

  @override
  Future<bool> confirmEmailVerified() async {
    state = const AuthState(jwtToken: 'test-jwt');
    return true;
  }
}

/// Google signs in, then the server asks for the terms before the account.
class _ConsentAuth extends FakeAuthService {
  _ConsentAuth({required this.policyUpdate}) : super(loggedIn: false);

  final bool policyUpdate;

  @override
  Future<void> signInWithGoogle({bool acceptedTerms = false}) async =>
      state = AuthState(consentRequired: true, policyUpdate: policyUpdate);

  @override
  Future<void> acceptTermsAndRetry() async {
    acceptTermsCalls++;
    state = const AuthState(jwtToken: 'test-jwt');
  }
}

class _User extends Fake implements User {
  @override
  String get uid => 'ada';

  @override
  String? get email => 'ada@example.com';
}
