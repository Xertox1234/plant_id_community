import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'firebase_options.dart';
import 'core/theme/app_theme.dart';
import 'config/density_notifier.dart';
import 'config/theme_provider.dart';
import 'core/constants/app_brand.dart';
import 'core/routing/app_router.dart';
import 'features/auth/consent_sheet.dart';
import 'features/auth/password_reset_link.dart';
import 'features/scan/widgets/scan_job_pill.dart';
import 'features/forum/services/forum_link_launcher.dart';
import 'features/my_plants/reminders/care_reminder_scheduler.dart';
import 'services/auth_service.dart';
import 'services/push_foreground_presenter.dart';
import 'services/push_message_router_service.dart';
import 'shared/root_navigator.dart';
import 'shared/root_scaffold_messenger.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    // Initialize Firebase with environment-based configuration
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    FirebaseMessaging.onBackgroundMessage(pushBackgroundMessageHandler);
  } catch (error) {
    runApp(ConfigurationErrorApp(error: error));
    return;
  }

  // Local care reminders; the tap that launched the app goes to the router.
  // Bounded: a plugin that hangs or throws must not hold the app on the
  // splash; the app then starts without the launch tap.
  final launchPayload = await boundedCareReminderInit(
    initCareReminderNotifications,
  );

  runApp(
    ProviderScope(
      overrides: [
        localNotificationLaunchPayloadProvider.overrideWithValue(launchPayload),
      ],
      child: const MyApp(),
    ),
  );
}

class ConfigurationErrorApp extends StatelessWidget {
  const ConfigurationErrorApp({required this.error, super.key});

  final Object error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '${AppBrand.name} — Configuration Required',
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Firebase configuration is required',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 16),
                Text(error.toString()),
                const SizedBox(height: 16),
                const Text(
                  'Use .env.example as a reference and pass Firebase values '
                  'with --dart-define in local, CI, or release builds.',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MyApp extends ConsumerWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final density = ref.watch(densityProvider);
    final router = ref.watch(appRouterProvider);
    ref.watch(authServiceProvider);
    ref.watch(pushMessageRouterServiceProvider);
    // Foreground pushes: in-app banner + data refresh (todo 621).
    ref.watch(pushForegroundPresenterProvider);
    // Local care reminders follow My Plants (My Plants slice 3).
    ref.watch(careReminderSyncProvider);
    ref.listen<AuthState>(authServiceProvider, (previous, next) {
      // The exchange's 428: this new account needs the sign-up consent.
      // Opened over whatever screen is up; showConsentSheet ignores a second
      // call while one is open.
      if (next.consentRequired && previous?.consentRequired != true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // Cleared within the frame (a retry, a sign-out): nothing to ask.
          if (!ref.read(authServiceProvider).consentRequired) return;
          final navigatorContext = rootNavigatorKey.currentContext;
          if (navigatorContext != null) showConsentSheet(navigatorContext);
        });
      }

      final error = next.error;
      if (error == null || error == previous?.error) {
        // The conflict SnackBar has an action, so it persists until closed.
        // Take it down once the conflict is over (signed out, or in).
        if (previous?.unverifiedAccountConflict == true &&
            !next.unverifiedAccountConflict) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => rootScaffoldMessengerKey.currentState?.clearSnackBars(),
          );
        }
        return;
      }

      // An unverified-account 409 carries the way out: allauth's password reset
      // page, in the in-app browser (todo 447). With an action the SnackBar
      // persists until tapped or closed.
      final resetAction = next.unverifiedAccountConflict
          ? SnackBarAction(
              label: 'Forgot password?',
              onPressed: () => ref.read(forumLinkLauncherProvider)(
                ref.read(passwordResetUriProvider),
              ),
            )
          : null;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        final messenger = rootScaffoldMessengerKey.currentState;
        messenger
          ?..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(error),
              action: resetAction,
              // Explicit: the SDK default with an action. Cleared above when
              // the conflict ends.
              persist: resetAction != null,
              showCloseIcon: resetAction != null,
            ),
          );
      });
    });

    return MaterialApp.router(
      title: AppBrand.name,
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: rootScaffoldMessengerKey,
      theme: AppTheme.build(Brightness.light, density),
      darkTheme: AppTheme.build(Brightness.dark, density),
      themeMode: themeMode,
      routerConfig: router,
      // Above every route: the background scan job's progress follows the
      // user around the app (hidden on /camera, which shows it itself).
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          child!,
          Positioned(
            left: 16,
            right: 16,
            bottom: ScanJobPill.bottomOffset(context),
            child: const Material(
              type: MaterialType.transparency,
              child: ScanJobPill(),
            ),
          ),
        ],
      ),
    );
  }
}
