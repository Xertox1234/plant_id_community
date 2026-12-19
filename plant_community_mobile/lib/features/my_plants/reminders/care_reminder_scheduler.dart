import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../../services/auth_service.dart';
import '../../../services/push_registration_service.dart';
import '../data/my_plants_view.dart';
import '../data/pending_actions.dart';
import '../models/my_plant.dart';

/// Local care reminders (My Plants slice 3): the phone reminds about each
/// plant's next watering and fertilizing itself, and tells the server how
/// far ahead it covers (`local_care_until`) so the server skips the push
/// that would duplicate it.

/// Reminders fire at this local hour on the due date.
const int careReminderHour = 9;

/// How far ahead reminders are scheduled.
const Duration careReminderWindow = Duration(days: 30);

/// At most this many pending reminders. iOS keeps 64 pending notifications
/// per app; the rest of the app needs room.
const int careReminderCap = 48;

/// How long the mirror must be quiet before a resync.
const Duration careReminderDebounce = Duration(seconds: 2);

/// `SharedPreferences` key of the ids scheduled by the last sync.
const String careReminderIdsKey = 'my_plants.care_reminder_ids';

/// `SharedPreferences` key set once notification permission was asked.
const String careReminderAskedKey = 'my_plants.care_reminder_permission_asked';

const String _payloadPrefix = 'my-plants/';

const Map<String, String> _verbs = {
  'watering': 'Water',
  'fertilizing': 'Fertilize',
};

/// The notification payload that opens plant [uuid].
String careReminderPayload(String uuid) => '$_payloadPrefix$uuid';

/// The plant uuid of a reminder [payload], or null when it is not one.
String? plantUuidOfPayload(String? payload) {
  if (payload == null || !payload.startsWith(_payloadPrefix)) return null;
  return payload.substring(_payloadPrefix.length);
}

/// The notification id of [plantUuid]'s [taskType] reminder: FNV-1a (32-bit)
/// over the UTF-8 bytes of `uuid:type`, masked to 31 bits. Pure Dart, so the
/// same on every run and platform.
int stableId(String plantUuid, String taskType) {
  var hash = 0x811c9dc5;
  for (final byte in utf8.encode('$plantUuid:$taskType')) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash & 0x7fffffff;
}

/// What the scheduler needs from the notification plugin.
abstract interface class LocalNotifier {
  /// Whether notifications can be shown now. Never asks.
  Future<bool> hasPermission();

  /// Asks for notification permission (the OS asks once) and returns
  /// whether it is granted.
  Future<bool> ensurePermission();

  Future<void> schedule(
    int id,
    DateTime at,
    String title,
    String body,
    String payload,
  );

  Future<void> cancelIds(Iterable<int> ids);
}

class _Reminder {
  const _Reminder(this.id, this.due, this.at, this.title, this.payload);

  final int id;

  /// The task's `scheduled_date`, which the server compares to the horizon.
  final DateTime due;

  /// 9:00 local on the due date.
  final DateTime at;
  final String title;
  final String payload;
}

/// Keeps the phone's pending care reminders equal to the plants' next tasks.
class CareReminderScheduler {
  CareReminderScheduler(this._notifier, this._prefs);

  final LocalNotifier _notifier;
  final SharedPreferences _prefs;

  /// Syncs and cancels run one at a time, in call order.
  Future<void> _tail = Future.value();

  DateTime? _horizon;

  /// After a sync with permission granted: the end of the 30-day window, or,
  /// when the cap cut the list short, the due time of the last scheduled
  /// reminder (kept below the first dropped one), and in either case below
  /// any task due today whose 9:00 had already gone. The server never skips
  /// a push for a task the phone does not remind about; null when that
  /// leaves nothing ahead of now, or without permission.
  DateTime? get horizon => _horizon;

  /// Replaces the scheduled reminders with those of [plants] as of [now].
  Future<void> sync(List<MyPlant> plants, DateTime now) =>
      _serial(() => _sync(plants, now));

  /// Cancels every reminder this app scheduled (sign-out).
  Future<void> cancelAll() => _serial(() async {
    _horizon = null;
    await _cancelPrevious();
  });

  Future<void> _serial(Future<void> Function() body) {
    final next = _tail.then((_) => body());
    _tail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _sync(List<MyPlant> plants, DateTime now) async {
    _horizon = null;
    final withReminders = plants.where((p) => p.care.remindersEnabled);
    final bool granted;
    if (withReminders.isNotEmpty &&
        !(_prefs.getBool(careReminderAskedKey) ?? false)) {
      await _prefs.setBool(careReminderAskedKey, true);
      granted = await _notifier.ensurePermission();
    } else {
      granted = await _notifier.hasPermission();
    }

    await _cancelPrevious();
    if (!granted) return;

    final windowEnd = now.add(careReminderWindow);
    final candidates = <_Reminder>[];
    // The earliest task due today whose 9:00 has already gone: the phone
    // does not remind about it, so the horizon must not cover it.
    DateTime? missedToday;
    for (final plant in withReminders) {
      for (final entry in _verbs.entries) {
        final task = plant.nextTaskOf(entry.key);
        if (task == null || task.scheduledDate.isAfter(windowEnd)) continue;
        final reminder = _reminderOf(plant, task, entry.value, now);
        if (reminder != null) {
          candidates.add(reminder);
        } else if (daysUntil(task.scheduledDate, now) >= 0) {
          final due = task.scheduledDate;
          if (missedToday == null || due.isBefore(missedToday)) {
            missedToday = due;
          }
        }
      }
    }
    candidates.sort((a, b) => a.due.compareTo(b.due));

    final kept = candidates.take(careReminderCap).toList();
    final scheduled = <int>[];
    try {
      for (final r in kept) {
        scheduled.add(r.id);
        await _notifier.schedule(r.id, r.at, r.title, 'Due today', r.payload);
      }
    } finally {
      await _prefs.setStringList(careReminderIdsKey, [
        for (final id in scheduled) '$id',
      ]);
    }

    var horizon = windowEnd;
    if (candidates.length > careReminderCap) {
      final last = kept.last.due;
      final firstDropped = candidates[careReminderCap].due;
      horizon = last.isBefore(firstDropped)
          ? last
          : firstDropped.subtract(const Duration(seconds: 1));
    }
    if (missedToday != null) {
      final below = missedToday.subtract(const Duration(seconds: 1));
      if (below.isBefore(horizon)) horizon = below;
    }
    // A horizon already past covers nothing the phone still reminds about.
    _horizon = horizon.isAfter(now) ? horizon : null;
  }

  /// [task]'s reminder, or null when its 9:00 has already gone.
  static _Reminder? _reminderOf(
    MyPlant plant,
    NextTask task,
    String verb,
    DateTime now,
  ) {
    final taskType = task.taskType;
    final local = task.scheduledDate.toLocal();
    final at = DateTime(local.year, local.month, local.day, careReminderHour);
    // Late, or due today with 9:00 gone: the in-app list covers it, and
    // the horizon stays below a task due today (see _sync).
    if (!at.isAfter(now)) return null;
    return _Reminder(
      stableId(plant.uuid, taskType),
      task.scheduledDate,
      at,
      '$verb ${plant.commonName}',
      careReminderPayload(plant.uuid),
    );
  }

  Future<void> _cancelPrevious() async {
    final previous = [
      for (final s in _prefs.getStringList(careReminderIdsKey) ?? const [])
        ?int.tryParse(s),
    ];
    if (previous.isEmpty) return;
    await _notifier.cancelIds(previous);
    await _prefs.remove(careReminderIdsKey);
  }
}

// ------------------------------------------------------------------- plugin

const _channelId = 'care_reminders';
const _details = NotificationDetails(
  android: AndroidNotificationDetails(
    _channelId,
    'Care reminders',
    channelDescription: 'Watering and fertilizing reminders for your plants',
  ),
  iOS: DarwinNotificationDetails(),
);

/// [LocalNotifier] over `flutter_local_notifications`.
class PluginLocalNotifier implements LocalNotifier {
  PluginLocalNotifier(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;

  IOSFlutterLocalNotificationsPlugin? get _ios => _plugin
      .resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin
      >();

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();

  @override
  Future<bool> hasPermission() async {
    final ios = _ios;
    if (ios != null) return (await ios.checkPermissions())?.isEnabled ?? false;
    final android = _android;
    if (android != null) {
      return await android.areNotificationsEnabled() ?? false;
    }
    return false;
  }

  @override
  Future<bool> ensurePermission() async {
    final ios = _ios;
    if (ios != null) {
      return await ios.requestPermissions(alert: true, sound: true) ?? false;
    }
    final android = _android;
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    return false;
  }

  @override
  Future<void> schedule(
    int id,
    DateTime at,
    String title,
    String body,
    String payload,
  ) => _plugin.zonedSchedule(
    id: id,
    scheduledDate: tz.TZDateTime.from(at, tz.local),
    notificationDetails: _details,
    // Inexact: no exact-alarm permission needed; a few minutes late is fine.
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    title: title,
    body: body,
    payload: payload,
  );

  @override
  Future<void> cancelIds(Iterable<int> ids) async {
    for (final id in ids) {
      await _plugin.cancel(id: id);
    }
  }
}

/// Taps on a local notification while the app runs; read by the push
/// message router. [initCareReminderNotifications] feeds it.
final StreamController<String?> _localTaps =
    StreamController<String?>.broadcast();

/// Sets up the time zones and the plugin, without asking for permission.
/// Returns the payload of the notification that launched the app, if one
/// did. Never throws: reminders are not worth a failed launch.
Future<String?> initCareReminderNotifications() async {
  try {
    tz_data.initializeTimeZones();
    try {
      final zone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(zone.identifier));
    } catch (e) {
      // UTC stays: TZDateTime.from keeps the instant, so 9:00 local holds.
      if (kDebugMode) debugPrint('[REMINDERS] Local time zone unknown: $e');
    }
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        // Asked only when the first plant with reminders exists.
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: (response) =>
          _localTaps.add(response.payload),
    );
    final launch = await plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) {
      return launch?.notificationResponse?.payload;
    }
  } catch (e) {
    if (kDebugMode) debugPrint('[REMINDERS] Plugin setup failed: $e');
  }
  return null;
}

/// Local notification taps while the app runs.
final localNotificationTapsProvider = Provider<Stream<String?>>(
  (ref) => _localTaps.stream,
);

/// The payload of the local notification that launched the app; `main.dart`
/// overrides it.
final localNotificationLaunchPayloadProvider = Provider<String?>((ref) => null);

final localNotifierProvider = Provider<LocalNotifier>(
  (ref) => PluginLocalNotifier(FlutterLocalNotificationsPlugin()),
);

/// Keeps the reminders in step with My Plants for the app's lifetime:
/// resyncs [careReminderDebounce] after the view settles, cancels
/// everything on sign-out, and hands the horizon to push registration.
/// Watched from `MyApp`.
final careReminderSyncProvider = Provider<void>((ref) {
  Timer? debounce;
  CareReminderScheduler? scheduler;
  var hadUser = false;

  Future<CareReminderScheduler> schedulerOf() async =>
      scheduler ??= CareReminderScheduler(
        ref.read(localNotifierProvider),
        await ref.read(myPlantsPrefsProvider),
      );

  void report(DateTime? horizon) =>
      ref.read(pushRegistrationServiceProvider).setLocalCareHorizon(horizon);

  Future<void> run(Future<void> Function(CareReminderScheduler s) body) async {
    CareReminderScheduler? s;
    try {
      s = await schedulerOf();
      await body(s);
    } catch (e) {
      if (kDebugMode) debugPrint('[REMINDERS] Sync failed: $e');
    } finally {
      // Also after a failure: the horizon is null then, and the server must
      // not keep counting on reminders the phone may no longer have.
      report(s?.horizon);
    }
  }

  ref.listen<MyPlantsView>(myPlantsViewProvider, (_, view) {
    debounce?.cancel();
    final signedIn = ref.read(currentUserIdProvider) != null;
    if (!signedIn) {
      // Signed out (not merely never signed in): nothing may fire for the
      // account that left.
      if (hadUser) unawaited(run((s) => s.cancelAll()));
      hadUser = false;
      return;
    }
    hadUser = true;
    if (!view.loaded || view.error != null) return;
    debounce = Timer(careReminderDebounce, () {
      final now = ref.read(myPlantsClockProvider)();
      unawaited(run((s) => s.sync(view.plants, now)));
    });
  }, fireImmediately: true);

  ref.onDispose(() => debounce?.cancel());
});
