import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/features/profile/profile_screen.dart';
import 'package:plant_community_mobile/models/user_profile.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';

import '../events/support/phone_matrix.dart';
import '../forum/support/forum_test_support.dart';

final _mockDate = DateTime(2024, 1, 15);

UserProfile _mockProfile() => UserProfile(
  id: 1,
  username: 'testuser',
  email: 'test@example.com',
  firstName: 'Test',
  lastName: 'User',
  bio: 'A test gardener.',
  location: 'Test City',
  dateJoined: _mockDate,
);

/// Fake notifier that resolves to a fixed profile without hitting the backend,
/// so the screen renders its `data` branch (the `SingleChildScrollView`).
class _FakeUserProfileService extends UserProfileService {
  @override
  Future<UserProfile?> build() async => _mockProfile();
}

/// ProfileScreen reads auth BEFORE the profile provider (todo 384), so every
/// test here needs an auth override: the real `AuthService.build()` reaches
/// `FirebaseAuth.instance` and throws `[core/no-app]` under `flutter test`.
/// `isAuthenticated` is `jwtToken != null`, so a token is what "signed in"
/// means -- not a Firebase user.
class _FakeAuthService extends AuthService {
  _FakeAuthService({required this.loggedIn});
  final bool loggedIn;

  @override
  AuthState build() =>
      loggedIn ? const AuthState(jwtToken: 'test-jwt') : const AuthState();
}

/// Every master-switch save is refused with a 429: the shared 30/h
/// `profile_updates` throttle (todo 651). A refresh re-reads the unchanged
/// profile, never the network.
class _ThrottledUserProfileService extends UserProfileService {
  int updates = 0;

  @override
  Future<UserProfile?> build() async => _mockProfile();

  @override
  Future<UserProfile> fetchProfile() async => _mockProfile();

  @override
  Future<UserProfile?> updateProfile({
    String? firstName,
    String? lastName,
    String? bio,
    String? location,
    String? website,
    String? gardeningExperience,
    String? avatar,
    bool? emailNotifications,
    bool? plantIdNotifications,
    bool? forumNotifications,
    bool? usageRecords,
    bool? eventPushNotifications,
    bool? eventEmailNotifications,
  }) async {
    updates++;
    throw UserProfileException(
      'Failed to update profile: Too many requests. Please wait a moment and '
      'try again.',
      statusCode: 429,
    );
  }
}

Widget _wrap(AppDensity density, {bool loggedIn = true}) => ProviderScope(
  overrides: [
    authServiceProvider.overrideWith(
      () => _FakeAuthService(loggedIn: loggedIn),
    ),
    userProfileServiceProvider.overrideWith(_FakeUserProfileService.new),
    // The settings card reads forum/me/profile/ (todo 620): never the network.
    forumApiProvider.overrideWithValue(FakeForumApi()),
  ],
  child: MaterialApp(
    theme: AppTheme.build(Brightness.light, density),
    home: const ProfileScreen(),
  ),
);

void main() {
  testWidgets('scroll padding uses ext.padScreen (compact = 14)', (
    tester,
  ) async {
    // compact.padScreen == 14, which differs from BOTH the old hardcoded 16
    // AND the fallback's 18 — so this proves the real extension is wired and
    // the padding is density-responsive (not silently falling back).
    await tester.pumpWidget(_wrap(AppDensity.compact));
    await tester.pumpAndSettle();

    final scrollView = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    final padding = scrollView.padding as EdgeInsets?;
    expect(padding?.left, equals(14.0));
  });

  testWidgets('renders profile data without crashing', (tester) async {
    await tester.pumpWidget(_wrap(AppDensity.cozy));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Test User'), findsOneWidget);
  });

  testWidgets('signed out it offers sign-in instead of a failed fetch', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(AppDensity.cozy, loggedIn: false));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    // The regression this guards: signed out, the screen used to watch
    // userProfileServiceProvider, take a 401, and render "Failed to load
    // profile" over the raw exception plus a Retry that could never succeed --
    // on the one tab that is meant to offer sign-in (todo 384).
    expect(find.text('Failed to load profile'), findsNothing);
    expect(find.widgetWithText(ElevatedButton, 'Retry'), findsNothing);

    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    expect(
      find.widgetWithText(OutlinedButton, 'Create an account'),
      findsOneWidget,
    );
  });

  testWidgets('the pencil opens the edit-profile screen (todo 455)', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: AppRoutes.profile,
      routes: [
        GoRoute(
          path: AppRoutes.profile,
          builder: (_, _) => const ProfileScreen(),
        ),
        GoRoute(
          path: AppRoutes.editProfile,
          builder: (_, _) => const Text('edit profile screen'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authServiceProvider.overrideWith(
            () => _FakeAuthService(loggedIn: true),
          ),
          userProfileServiceProvider.overrideWith(_FakeUserProfileService.new),
          forumApiProvider.overrideWithValue(FakeForumApi()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Edit profile'));
    await tester.pumpAndSettle();

    expect(find.text('edit profile screen'), findsOneWidget);
    expect(find.text('Edit profile coming soon!'), findsNothing);
  });

  testWidgets('notification switches say what they do (todo 620)', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(AppDensity.cozy));
    await tester.pumpAndSettle();

    expect(find.text('Email notifications'), findsOneWidget);
    expect(find.text('Forum notifications'), findsOneWidget);
    expect(find.textContaining('forum digest included'), findsOneWidget);
    // The newsletter is not gated by the email master switch (todo 651).
    expect(
      find.textContaining('The blog newsletter has its own unsubscribe link'),
      findsOneWidget,
    );
    // The inert switch is relabelled, with no "Plant ID" branding (owner
    // decision 2026-10-12): nothing in production sends it.
    expect(find.text('Plant identification updates'), findsOneWidget);
    expect(find.text('Coming soon. Nothing is sent yet.'), findsOneWidget);
    expect(find.textContaining('Plant ID'), findsNothing);
    // The digest and per-event choices web Settings shows are here too.
    await tester.scrollUntilVisible(find.text('Weekly forum digest'), 200);
    expect(find.text('Weekly forum digest'), findsOneWidget);
    expect(find.text('Replies to topics you follow: Email'), findsOneWidget);
  });

  testWidgets(
    'a throttled master-switch save rolls back and says try later (todo 651)',
    (tester) async {
      final service = _ThrottledUserProfileService();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authServiceProvider.overrideWith(
              () => _FakeAuthService(loggedIn: true),
            ),
            userProfileServiceProvider.overrideWith(() => service),
            forumApiProvider.overrideWithValue(FakeForumApi()),
          ],
          child: MaterialApp(
            theme: AppTheme.build(Brightness.light, AppDensity.cozy),
            home: const ProfileScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      SwitchListTile master(String title) => tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, title),
      );
      for (final title in ['Email notifications', 'Forum notifications']) {
        await tester.scrollUntilVisible(find.text(title), 200);
        expect(master(title).value, isTrue);
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();

        expect(
          find.text('Too many changes. Try again in a few minutes.'),
          findsOneWidget,
        );
        // Never the raw exception.
        expect(find.textContaining('UserProfileException'), findsNothing);
        await tester.scrollUntilVisible(find.text(title), 200);
        expect(master(title).value, isTrue); // rolled back: still on
        ScaffoldMessenger.of(
          tester.element(find.text(title)),
        ).removeCurrentSnackBar();
        await tester.pumpAndSettle();
      }
      expect(service.updates, 2);
    },
  );

  group('event notice switches', () {
    const heldBack =
        'Event email is held back while Email notifications is off.';
    final push = find.widgetWithText(SwitchListTile, 'Push');
    final email = find.widgetWithText(SwitchListTile, 'Email');

    bool isOn(WidgetTester tester, Finder tile) =>
        tester.widget<SwitchListTile>(tile).value;

    Future<void> tap(WidgetTester tester, Finder tile) async {
      await tester.ensureVisible(tile);
      await tester.pump();
      await tester.tap(tile);
      await tester.pump();
    }

    testWidgets('come after Usage records and before the forum card', (
      tester,
    ) async {
      await _pumpAccount(tester, _AccountApi());

      final tops = [
        for (final text in [
          'Usage records',
          'Events you’re attending',
          'When a date is cancelled, moved or back on.',
          'Push',
          'Email',
          'Forum notifications by event',
        ])
          tester.getTopLeft(find.text(text)).dy,
      ];
      expect(tops, [...tops]..sort());
      expect(isOn(tester, push), isTrue);
      expect(isOn(tester, email), isTrue);
    });

    testWidgets('each_switch_saves_its_own_field', (tester) async {
      final api = _AccountApi();
      await _pumpAccount(tester, api);

      await tap(tester, push);
      await tester.pumpAndSettle();
      expect(api.saves.last, {'event_push_notifications': false});
      expect(isOn(tester, push), isFalse);
      expect(isOn(tester, email), isTrue);

      await tap(tester, email);
      await tester.pumpAndSettle();
      expect(api.saves.last, {'event_email_notifications': false});

      await tap(tester, push);
      await tester.pumpAndSettle();
      expect(api.saves.last, {'event_push_notifications': true});
      expect(isOn(tester, push), isTrue);
      expect(isOn(tester, email), isFalse);
      expect(api.saves, hasLength(3));
    });

    testWidgets('one is saved at a time', (tester) async {
      final api = _AccountApi();
      await _pumpAccount(tester, api);
      final gate = api.gate = Completer<void>();

      await tap(tester, push);
      await tap(tester, push);
      await tap(tester, email);
      expect(api.saves, [
        {'event_push_notifications': false},
      ]);

      gate.complete();
      await tester.pumpAndSettle();
      await tap(tester, email);
      await tester.pumpAndSettle();
      expect(api.saves, hasLength(2));
    });

    testWidgets('a_failed_save_goes_back', (tester) async {
      final api = _AccountApi()
        ..failure = ApiException('Not now.', statusCode: 400);
      await _pumpAccount(tester, api);

      for (final tile in [push, email]) {
        await tap(tester, tile);
        await tester.pumpAndSettle();

        expect(
          find.text('Failed to update preferences: Not now.'),
          findsOneWidget,
        );
        expect(isOn(tester, tile), isTrue);
        ScaffoldMessenger.of(tester.element(tile)).removeCurrentSnackBar();
        await tester.pumpAndSettle();
      }

      // And it can be tried again.
      api.failure = null;
      await tap(tester, email);
      await tester.pumpAndSettle();
      expect(isOn(tester, email), isFalse);
    });

    testWidgets('leaving the screen during a save is quiet', (tester) async {
      final api = _AccountApi();
      await _pumpAccount(tester, api);
      final gate = api.gate = Completer<void>();
      api.failure = ApiException('Not now.', statusCode: 400);
      await tap(tester, push);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ProfileScreen)),
      );
      final account = container.listen(userProfileServiceProvider, (_, _) {});
      unawaited(
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .pushReplacement(
              MaterialPageRoute<void>(builder: (_) => const Text('Elsewhere')),
            ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ProfileScreen, skipOffstage: false), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Elsewhere'), findsOneWidget);
      expect(account.read().value?.eventPushNotifications, isTrue);
    });

    testWidgets('held_back_line_shows_with_account_email_off', (tester) async {
      final semantics = tester.ensureSemantics();
      final api = _AccountApi();
      await _pumpAccount(tester, api);
      expect(find.text(heldBack), findsNothing);

      await tap(
        tester,
        find.widgetWithText(SwitchListTile, 'Email notifications'),
      );
      await tester.pumpAndSettle();
      expect(find.text(heldBack), findsOneWidget);
      // Read with its switch, and announced when it comes.
      await tester.ensureVisible(email);
      await tester.pump();
      final node = tester.getSemantics(email).getSemanticsData();
      expect(node.label, 'Event email notifications\n$heldBack');
      expect(node.flagsCollection.isLiveRegion, isTrue);
      expect(node.flagsCollection.isToggled, Tristate.isTrue);

      // It says why, and takes nothing away.
      await tap(tester, email);
      await tester.pumpAndSettle();
      expect(api.saves.last, {'event_email_notifications': false});

      await tap(
        tester,
        find.widgetWithText(SwitchListTile, 'Email notifications'),
      );
      await tester.pumpAndSettle();
      expect(find.text(heldBack), findsNothing);
      semantics.dispose();
    });

    testWidgets('the forum master switch does not hold event email back', (
      tester,
    ) async {
      await _pumpAccount(tester, _AccountApi({'forum_notifications': false}));
      expect(find.text(heldBack), findsNothing);
    });

    group('fits', () {
      setUpAll(loadAppFonts);
      for (final phone in testPhones) {
        testWidgets(phoneName(phone), (tester) async {
          await _pumpAccount(
            tester,
            _AccountApi({'email_notifications': false}),
            phone: phone,
            height: 6000,
          );

          expect(tester.takeException(), isNull);
          final line = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.text(heldBack),
              matching: find.byType(RichText),
            ),
          );
          final word = heldBack.indexOf('notifications');
          expect(
            line.getBoxesForSelection(
              TextSelection(baseOffset: word, extentOffset: word + 13),
            ),
            hasLength(1),
            reason: 'a word broken over two lines',
          );
          for (final tile in [push, email]) {
            expect(tester.getSize(tile).height, greaterThanOrEqualTo(48));
            expect(tester.getRect(tile).right, lessThanOrEqualTo(phone.width));
          }
          await expectAccessible(tester);
        });
      }
    });
  });
}

/// The account's switches on a server, behind the app's own profile service.
class _AccountApi extends ApiService {
  _AccountApi([Map<String, dynamic> stored = const {}])
    : _stored = {
        'id': 1,
        'username': 'testuser',
        'email': 'test@example.com',
        'date_joined': '2026-01-01T00:00:00Z',
        ...stored,
      },
      super(baseUrl: 'http://fake.local', authToken: 'test-jwt');

  final Map<String, dynamic> _stored;
  final saves = <Map<String, dynamic>>[];
  Completer<void>? gate;
  ApiException? failure;

  Response<dynamic> _answer(Object data) =>
      Response(requestOptions: RequestOptions(), data: data);

  @override
  Future<Response<dynamic>> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async => _answer({..._stored});

  @override
  Future<Response<dynamic>> patch(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    saves.add(data as Map<String, dynamic>);
    await gate?.future;
    if (failure case final failure?) throw failure;
    _stored.addAll(data);
    return _answer({
      'user': {..._stored},
    });
  }
}

Future<void> _pumpAccount(
  WidgetTester tester,
  _AccountApi api, {
  TestPhone phone = usualPhone,
  double height = 852,
}) async {
  tester.view.physicalSize = Size(phone.width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authServiceProvider.overrideWith(
          () => _FakeAuthService(loggedIn: true),
        ),
        apiServiceProvider.overrideWithValue(api),
        forumApiProvider.overrideWithValue(FakeForumApi()),
      ],
      child: MaterialApp(
        theme: AppTheme.build(phone.brightness, AppDensity.cozy),
        builder: (context, app) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(phone.scale)),
          child: app!,
        ),
        home: const ProfileScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
