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
/// plant's next watering and fertilizing itself, and tells the server which
/// reminders it holds (`local_care_claims`: task uuid and scheduled date) so
/// the server skips exactly the pushes that would duplicate them. iOS only:
/// Android gets the server's push ([localCareRemindersOnProvider]).

/// Reminders fire at this local hour on the due date.
const int careReminderHour = 9;

/// How far ahead reminders are scheduled.
const Duration careReminderWindow = Duration(days: 30);

/// At most this many pending reminders. iOS keeps 64 pending notifications
/// per app; the rest of the app needs room.
const int careReminderCap = 48;

/// How long the mirror must be quiet before a resync.
const Duration careReminderDebounce = Duration(seconds: 2);

/// `SharedPreferences` key of the reminders the last sync scheduled: one
/// JSON object per reminder (`id`, `task`, `due`, `at`).
const String careReminderRecordsKey = 'my_plants.care_reminder_records';

/// The ids-only list older builds kept: read once, to cancel them all.
const String _legacyIdsKey = 'my_plants.care_reminder_ids';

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

/// One scheduled reminder, as recorded in prefs.
class _Reminder {
  const _Reminder(this.id, this.taskUuid, this.due, this.at);

  final int id;

  /// The care task's uuid; null for a task the mirror gave none (never
  /// claimed).
  final String? taskUuid;

  /// The task's `scheduled_date`, which the server matches a claim against.
  final DateTime due;

  /// 9:00 local on the due date.
  final DateTime at;

  String encode() => jsonEncode({
    'id': id,
    'task': taskUuid,
    'due': due.toUtc().toIso8601String(),
    'at': at.toUtc().toIso8601String(),
  });

  static _Reminder? decode(String raw) {
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      return _Reminder(
        j['id'] as int,
        j['task'] as String?,
        DateTime.parse(j['due'] as String),
        DateTime.parse(j['at'] as String),
      );
    } catch (_) {
      return null;
    }
  }
}

bool _sameLocalDay(DateTime a, DateTime b) {
  final x = a.toLocal(), y = b.toLocal();
  return x.year == y.year && x.month == y.month && x.day == y.day;
}

/// Keeps the phone's pending care reminders equal to the plants' next tasks.
class CareReminderScheduler {
  CareReminderScheduler(this._notifier, this._prefs);

  final LocalNotifier _notifier;
  final SharedPreferences _prefs;

  /// Syncs and cancels run one at a time, in call order.
  Future<void> _tail = Future.value();

  List<LocalCareClaim> _claims = const [];

  /// After a sync: every recorded reminder with a task uuid that has not
  /// fired yet, or fired today (it keeps its claim, so opening the app at
  /// 10:00 does not unclaim the 9:00 reminder of a task due at 17:00).
  /// Empty without permission, after a failed sync and after [cancelAll].
  List<LocalCareClaim> get claims => _claims;

  /// Replaces the scheduled reminders with those of [plants] as of [now].
  Future<void> sync(List<MyPlant> plants, DateTime now) =>
      _serial(() => _sync(plants, now));

  /// Cancels every reminder this app scheduled (sign-out).
  Future<void> cancelAll() => _serial(() async {
    _claims = const [];
    final previous = _readRecords();
    await _notifier.cancelIds([...previous.map((r) => r.id), ..._legacyIds()]);
    await _prefs.remove(careReminderRecordsKey);
    await _prefs.remove(_legacyIdsKey);
  });

  /// The claims of the reminders an earlier run recorded in [prefs], by the
  /// rule of [claims] as of [now]: those still to fire, and those that fired
  /// today. Null when none are recorded (a cold start then leaves the
  /// server's claims as they are).
  static List<LocalCareClaim>? storedClaimsIn(
    SharedPreferences prefs,
    DateTime now,
  ) {
    final raw = prefs.getStringList(careReminderRecordsKey);
    if (raw == null || raw.isEmpty) return null;
    return List.unmodifiable([
      for (final r in raw.map(_Reminder.decode).nonNulls)
        if (r.at.isAfter(now) || _sameLocalDay(r.at, now))
          if (r.taskUuid case final uuid?)
            LocalCareClaim(taskUuid: uuid, scheduledDate: r.due),
    ]);
  }

  /// Whether a previous sync left reminders recorded in [prefs].
  static bool hasRecordsIn(SharedPreferences prefs) =>
      (prefs.getStringList(careReminderRecordsKey) ?? const []).isNotEmpty ||
      (prefs.getStringList(_legacyIdsKey) ?? const []).isNotEmpty;

  Future<void> _serial(Future<void> Function() body) {
    final next = _tail.then((_) => body());
    _tail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _sync(List<MyPlant> plants, DateTime now) async {
    _claims = const [];
    final withReminders = plants.where((p) => p.care.remindersEnabled);
    final bool granted;
    if (withReminders.isNotEmpty &&
        !(_prefs.getBool(careReminderAskedKey) ?? false)) {
      await _prefs.setBool(careReminderAskedKey, true);
      granted = await _notifier.ensurePermission();
    } else {
      granted = await _notifier.hasPermission();
    }

    // Reminders still to fire are cancelled and rebuilt. One that fired
    // today is left in the tray and keeps its record (and claim); older
    // ones are dropped. A legacy ids-only list is cancelled whole.
    final previous = _readRecords();
    final firedToday = [
      for (final r in previous)
        if (!r.at.isAfter(now) && _sameLocalDay(r.at, now)) r,
    ];
    await _notifier.cancelIds([
      for (final r in previous)
        if (r.at.isAfter(now)) r.id,
      ..._legacyIds(),
    ]);
    await _prefs.remove(_legacyIdsKey);
    if (!granted) {
      await _prefs.remove(careReminderRecordsKey);
      return;
    }

    final windowEnd = now.add(careReminderWindow);
    final candidates = <(_Reminder, String, String)>[];
    for (final plant in withReminders) {
      for (final entry in _verbs.entries) {
        final task = plant.nextTaskOf(entry.key);
        if (task == null || task.scheduledDate.isAfter(windowEnd)) continue;
        final reminder = _reminderOf(plant, task, now);
        if (reminder != null) {
          candidates.add((
            reminder,
            '${entry.value} ${plant.commonName}',
            careReminderPayload(plant.uuid),
          ));
        }
      }
    }
    candidates.sort((a, b) => a.$1.due.compareTo(b.$1.due));

    final scheduled = <_Reminder>[];
    try {
      for (final (r, title, payload) in candidates.take(careReminderCap)) {
        await _notifier.schedule(r.id, r.at, title, 'Due today', payload);
        scheduled.add(r);
      }
    } finally {
      await _prefs.setStringList(careReminderRecordsKey, [
        for (final r in [...firedToday, ...scheduled]) r.encode(),
      ]);
    }
    _claims = List.unmodifiable([
      for (final r in [...scheduled, ...firedToday])
        if (r.taskUuid case final uuid?)
          LocalCareClaim(taskUuid: uuid, scheduledDate: r.due),
    ]);
  }

  /// [task]'s reminder, or null when its 9:00 has already gone (late, or
  /// due today after 9:00: the in-app list covers it, and with no claim
  /// the server pushes it).
  static _Reminder? _reminderOf(MyPlant plant, NextTask task, DateTime now) {
    final local = task.scheduledDate.toLocal();
    final at = DateTime(local.year, local.month, local.day, careReminderHour);
    if (!at.isAfter(now)) return null;
    return _Reminder(
      stableId(plant.uuid, task.taskType),
      task.uuid,
      task.scheduledDate,
      at,
    );
  }

  List<_Reminder> _readRecords() => [
    for (final raw in _prefs.getStringList(careReminderRecordsKey) ?? const [])
      ?_Reminder.decode(raw),
  ];

  List<int> _legacyIds() => [
    for (final s in _prefs.getStringList(_legacyIdsKey) ?? const [])
      ?int.tryParse(s),
  ];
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

/// How long `main()` waits for [initCareReminderNotifications].
const careReminderInitTimeout = Duration(seconds: 3);

/// Runs [init] (in the app, [initCareReminderNotifications]) for at most
/// [timeout]. A plugin that hangs or throws must not hold the app on its
/// splash: the app then starts without the launch tap's payload.
Future<String?> boundedCareReminderInit(
  Future<String?> Function() init, {
  Duration timeout = careReminderInitTimeout,
}) async {
  try {
    return await init().timeout(timeout);
  } catch (e) {
    if (kDebugMode) debugPrint('[REMINDERS] Init failed: ${e.runtimeType}');
    return null;
  }
}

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

/// Whether this phone schedules its own care reminders. Not on Android: a
/// force-stop there clears every scheduled alarm (confirmed on a Samsung,
/// 2026-12-19), so Android relies on the server's care push instead, and a
/// sync cancels any reminders an earlier build scheduled. Push registration
/// reports no claims on Android either.
final localCareRemindersOnProvider = Provider<bool>(
  (ref) => defaultTargetPlatform != TargetPlatform.android,
);

final localNotifierProvider = Provider<LocalNotifier>(
  (ref) => PluginLocalNotifier(FlutterLocalNotificationsPlugin()),
);

/// Keeps the reminders in step with My Plants for the app's lifetime:
/// resyncs [careReminderDebounce] after the view settles, and hands the
/// claims to push registration. When the account changes (a sign-out, or a
/// direct switch to another account) every reminder is cancelled and no
/// claims are reported, before the next account's plants load; a cold start
/// with no account cancels any reminders a previous run left. Watched from
/// `MyApp`.
final careReminderSyncProvider = Provider<void>((ref) {
  Timer? debounce;
  CareReminderScheduler? scheduler;
  String? lastUid;

  Future<CareReminderScheduler> schedulerOf() async =>
      scheduler ??= CareReminderScheduler(
        ref.read(localNotifierProvider),
        await ref.read(myPlantsPrefsProvider),
      );

  void report(List<LocalCareClaim> claims) =>
      ref.read(pushRegistrationServiceProvider).setLocalCareClaims(claims);

  // A cold start's first registration carries the reminders an earlier run
  // left, not an empty list that would wipe the server's claims before the
  // first sync reports.
  ref
      .read(pushRegistrationServiceProvider)
      .setColdStartClaimsLoader(
        () async => CareReminderScheduler.storedClaimsIn(
          await ref.read(myPlantsPrefsProvider),
          ref.read(myPlantsClockProvider)(),
        ),
      );

  Future<void> run(Future<void> Function(CareReminderScheduler s) body) async {
    CareReminderScheduler? s;
    try {
      s = await schedulerOf();
      await body(s);
    } catch (e) {
      if (kDebugMode) debugPrint('[REMINDERS] Sync failed: ${e.runtimeType}');
    } finally {
      // Also after a failure: the claims are empty then, and the server must
      // not keep counting on reminders the phone may no longer have.
      report(s?.claims ?? const []);
    }
  }

  /// A cold start signed out, or any start on a phone without local
  /// reminders (Android): touches the plugin only when a previous run left
  /// reminders behind. On Android this does not wait for the plants to load,
  /// since the server pushes again as soon as registration sends no claims.
  Future<void> cancelLeftovers({bool signedInToo = false}) async {
    try {
      final prefs = await ref.read(myPlantsPrefsProvider);
      if (!CareReminderScheduler.hasRecordsIn(prefs)) return;
    } catch (_) {
      return; // No prefs (a plain widget test): nothing was left.
    }
    // Signed in meanwhile: its sync cancels.
    if (lastUid != null && !signedInToo) return;
    await run((s) => s.cancelAll());
  }

  void onView(MyPlantsView view) {
    debounce?.cancel();
    final uid = ref.read(currentUserIdProvider);
    // The account listener below handles a change first.
    if (uid == null || uid != lastUid) return;
    if (!view.loaded || view.error != null) return;
    debounce = Timer(careReminderDebounce, () {
      if (ref.read(currentUserIdProvider) != uid) return;
      final now = ref.read(myPlantsClockProvider)();
      final plants = ref.read(localCareRemindersOnProvider)
          ? view.plants
          : const <MyPlant>[];
      unawaited(run((s) => s.sync(plants, now)));
    });
  }

  var started = false;
  ref.listen<String?>(currentUserIdProvider, (_, uid) {
    if (!started) {
      started = true;
      lastUid = uid;
      // Android also when the account restores while this runs: a cold
      // start usually sees no account first.
      final localOn = ref.read(localCareRemindersOnProvider);
      if (uid == null || !localOn) {
        unawaited(cancelLeftovers(signedInToo: !localOn));
      }
      return;
    }
    if (uid == lastUid) return;
    final previous = lastUid;
    lastUid = uid;
    debounce?.cancel();
    // Nothing may fire for the account that left, and the server must not
    // skip a push for the next one on its reminders.
    if (previous != null) unawaited(run((s) => s.cancelAll()));
    if (uid != null) onView(ref.read(myPlantsViewProvider));
  }, fireImmediately: true);

  ref.listen<MyPlantsView>(
    myPlantsViewProvider,
    (_, view) => onView(view),
    fireImmediately: true,
  );

  ref.onDispose(() => debounce?.cancel());
});
