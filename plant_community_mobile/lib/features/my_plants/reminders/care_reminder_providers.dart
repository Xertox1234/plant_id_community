import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../../../core/routing/app_router.dart';
import '../../../services/auth_service.dart';
import '../../../services/push_message_router_service.dart';
import '../../../services/push_registration_service.dart';
import '../providers.dart';
import 'care_reminder_scheduler.dart';

/// [CareNotifications] on `flutter_local_notifications` 23.
class PluginCareNotifications implements CareNotifications {
  PluginCareNotifications([FlutterLocalNotificationsPlugin? plugin])
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'care_reminders',
      'Care reminders',
      channelDescription: 'When a plant is due for water or fertilizer.',
    ),
    iOS: DarwinNotificationDetails(),
  );

  @override
  Future<bool> initialize({
    required void Function(String? payload) onTap,
  }) async {
    // The device's IANA zone, so 09:00 is the phone's 09:00 (an unknown
    // zone throws: no local reminders, and the server's push stays on).
    tzdata.initializeTimeZones();
    final zone = (await FlutterTimezone.getLocalTimezone()).identifier;
    tz.setLocalLocation(tz.getLocation(zone));
    // iOS asks nothing here: the app asks once, through FCM, after login.
    // With no permission to request, iOS answers false; that is not a
    // failure, so the answer is ignored and only a throw means "not ready".
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: (response) => onTap(response.payload),
    );
    return true;
  }

  @override
  Future<String?> launchPayload() async {
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    return details.notificationResponse?.payload;
  }

  @override
  Future<List<PendingNotificationRequest>> pending() =>
      _plugin.pendingNotificationRequests();

  @override
  Future<void> cancel(int id) => _plugin.cancel(id: id);

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required String payload,
    required tz.TZDateTime at,
  }) => _plugin.zonedSchedule(
    id: id,
    title: title,
    body: body,
    scheduledDate: at,
    notificationDetails: _details,
    // Inexact: no SCHEDULE_EXACT_ALARM permission, and a few minutes'
    // drift does not matter for a care reminder.
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    payload: payload,
  );
}

final careNotificationsProvider = Provider<CareNotifications>(
  (ref) => PluginCareNotifications(),
);

final careReminderLogProvider = Provider<CareReminderLog>(
  (ref) => const SecureCareReminderLog(),
);

/// The app's care-reminder scheduler. Watched from `MyApp`, so it follows
/// the mirror for the app's whole life, not only while My Plants is open.
///
/// - Signed out: My Plants is never read (it reaches Firestore). A sign-out
///   (an account, then none) cancels every reminder this phone scheduled,
///   at once, dropping a still-debounced schedule.
///   The signed-out state at launch, before the session is restored, does
///   nothing, so it cannot cancel a reminder the restore would keep.
/// - Signed in: every [AsyncData] of [myPlantsProvider] is scheduled,
///   debounced 2 s. Loading and error states are skipped.
/// - Taps open the payload's plant; a tap that launched the app waits for
///   the session restore first.
final careReminderSchedulerProvider = Provider<CareReminderScheduler>((ref) {
  final push = ref.watch(pushRegistrationServiceProvider);
  final scheduler = CareReminderScheduler(
    notifications: ref.watch(careNotificationsProvider),
    log: ref.watch(careReminderLogProvider),
    pushStatus: push.status,
    enabledFlag: ref.watch(localCareRemindersFlagProvider),
    onResynced: push.careRemindersResynced,
  );
  final taps = CareReminderTaps(
    go: (route) => ref.read(appRouterProvider).go(route),
    awaitAuthRestore: ref.read(authRestoreWaiterProvider),
  );

  unawaited(
    scheduler.start(onTap: (payload) => unawaited(taps.handle(payload))).then((
      launch,
    ) {
      if (launch != null) {
        unawaited(taps.handle(launch, coldStart: true));
      }
    }),
  );

  ProviderSubscription<AsyncValue<MyPlantsView>>? plants;
  void follow(String? previous, String? uid) {
    plants?.close();
    plants = null;
    if (uid == null) {
      // At once, not debounced: a reminder must not fire for an account
      // that just left this phone. sync drops a pending schedule too.
      if (previous != null) unawaited(scheduler.sync(const []));
      return;
    }
    plants = ref.listen<AsyncValue<MyPlantsView>>(myPlantsProvider, (_, next) {
      if (next case AsyncData(:final value)) scheduler.schedule(value.$1);
    }, fireImmediately: true);
  }

  ref.listen<String?>(currentUserIdProvider, follow, fireImmediately: true);
  ref.onDispose(() {
    plants?.close();
    scheduler.dispose();
  });
  return scheduler;
});
