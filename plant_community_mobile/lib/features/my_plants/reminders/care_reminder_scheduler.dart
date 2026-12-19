import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../../services/push_registration_service.dart';
import '../models/my_plant.dart';

/// The route every care reminder opens (and its payload prefix).
const String careReminderRoutePrefix = '/my-plants/';
const String _myPlantsRoute = '/my-plants';

/// The most care reminders this scheduler keeps pending. iOS keeps only the
/// 64 soonest pending local notifications of an app and drops the rest
/// without telling it; 60 leaves headroom for the app's other notifications.
/// Over it, the scheduler schedules none and reports local reminders off,
/// so the server's care push keeps reaching this phone instead (PR #1509
/// review).
const int careReminderPendingCap = 60;

/// The local notification plugin, behind the few calls the scheduler makes,
/// so it can be tested with a fake ([PluginCareNotifications] is the real
/// one).
abstract class CareNotifications {
  /// True when the plugin and the time zone are ready to schedule. Never
  /// asks for permission: the app asks once, through FCM, after login.
  Future<bool> initialize({required void Function(String? payload) onTap});

  /// The payload of the notification that launched the app, if one did.
  Future<String?> launchPayload();

  Future<List<PendingNotificationRequest>> pending();

  Future<void> cancel(int id);

  /// Replaces any notification with the same [id].
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required String payload,
    required tz.TZDateTime at,
  });
}

/// Which (reminder id, due date) pairs were scheduled to fire "in a minute"
/// or at a 09:00 that has now passed, so a later sync the same day does not
/// fire them again. Injectable, like `SeenRejectionsStore`.
abstract class CareReminderLog {
  Future<Set<String>> load();

  Future<void> save(Set<String> keys);
}

/// [CareReminderLog] in flutter_secure_storage (the app's device store).
/// Total: a failed read is an empty log.
class SecureCareReminderLog implements CareReminderLog {
  const SecureCareReminderLog([this._storage = const FlutterSecureStorage()]);

  static const key = 'my_plants_care_reminder_log';

  final FlutterSecureStorage _storage;

  @override
  Future<Set<String>> load() async {
    try {
      final raw = await _storage.read(key: key);
      if (raw == null) return {};
      final data = jsonDecode(raw);
      return data is List
          ? {for (final k in data) ?(k is String ? k : null)}
          : {};
    } catch (_) {
      return {};
    }
  }

  @override
  Future<void> save(Set<String> keys) async {
    try {
      await _storage.write(key: key, value: jsonEncode(keys.toList()));
    } catch (_) {
      // Worst case a reminder already shown today shows once more.
    }
  }
}

/// The notification id of one plant's reminder of one care type.
///
/// The brief says `plantUuid.hashCode ^ type.index`; Dart's
/// `String.hashCode` is not stable across runs, so a reminder scheduled
/// before a restart would get a different id afterwards and could never be
/// cancelled. 32-bit FNV-1a over the uuid's UTF-8 bytes is fixed, then
/// XOR the type and masked to 31 bits (Android ids are signed 32-bit).
int careReminderId(String plantUuid, CareType type) {
  var h = 0x811c9dc5;
  for (final b in utf8.encode(plantUuid)) {
    h ^= b;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return (h ^ type.index) & 0x7fffffff;
}

/// Schedules one local notification per due care task, so reminders fire
/// offline (My Plants slice 3 Task 8). While [enabled], the push
/// registration tells the server (`local_care_reminders`), and the server's
/// care push skips this device: each due task notifies once.
///
/// - A task due on a future day fires at that day's local 09:00; one due
///   today fires at 09:00, or a minute from now once 09:00 has passed (only
///   once per task and due date, see [CareReminderLog]).
/// - An overdue task (due before today) gets none: the list's Needs care
///   strip covers it.
/// - A plant with reminders off, and a task awaiting the server (just
///   logged on this phone; its due date is a local guess), get none.
/// - Every notification it owns that is not wanted any more is cancelled.
///   Owned = payload under [careReminderRoutePrefix] and an id that
///   [careReminderId] gives for that payload's uuid, so another
///   notification of the app is never touched.
class CareReminderScheduler {
  CareReminderScheduler({
    required CareNotifications notifications,
    required CareReminderLog log,
    required ValueListenable<PushStatus> pushStatus,
    ValueNotifier<bool>? enabledFlag,
    VoidCallback? onResynced,
    DateTime Function()? clock,
    tz.Location Function()? location,
  }) : _notifications = notifications,
       _onResynced = onResynced,
       _log = log,
       _pushStatus = pushStatus,
       _enabledFlag = enabledFlag ?? ValueNotifier(false),
       _ownsFlag = enabledFlag == null,
       _clock = clock ?? DateTime.now,
       _location = location ?? (() => tz.local) {
    _pushStatus.addListener(_onPushStatus);
  }

  final CareNotifications _notifications;
  final CareReminderLog _log;
  final ValueListenable<PushStatus> _pushStatus;
  final ValueNotifier<bool> _enabledFlag;
  final bool _ownsFlag;

  /// Called after a sync that changed what is scheduled while [enabled]
  /// stayed on (a change of [enabled] reaches the server through the flag
  /// itself). The push registration re-registers, so the server's care
  /// push skips this phone only for tasks it has scheduled.
  final VoidCallback? _onResynced;
  final DateTime Function() _clock;
  final tz.Location Function() _location;

  static const Duration debounce = Duration(seconds: 2);

  bool _ready = false;
  bool _disposed = false;

  /// The last sync wanted more than [careReminderPendingCap] reminders.
  bool _overCap = false;
  List<MyPlant>? _lastPlants;
  Timer? _debounce;
  Future<void> _queue = Future.value();

  /// What each owned id was last scheduled as, this process.
  final Map<int, String> _scheduled = {};

  /// True once the plugin is ready and notification permission is granted.
  /// What the push registration sends as `local_care_reminders`.
  bool get enabled => _enabledFlag.value;

  /// Completes when every sync asked for so far has run.
  Future<void> get idle => _queue;

  /// Initialises the plugin. Returns the payload of the notification that
  /// launched the app, if one did. Never throws.
  Future<String?> start({required void Function(String? payload) onTap}) async {
    try {
      _ready = await _notifications.initialize(onTap: onTap);
    } catch (e) {
      if (kDebugMode) debugPrint('[CARE] Local reminders unavailable: $e');
      _ready = false;
    }
    if (_disposed) return null;
    _recompute();
    final plants = _lastPlants;
    if (plants != null) unawaited(sync(plants));
    if (!_ready) return null;
    try {
      return await _notifications.launchPayload();
    } catch (_) {
      return null;
    }
  }

  /// [sync], debounced: the mirror can change several times in a row.
  void schedule(List<MyPlant> plants) {
    _lastPlants = plants;
    _debounce?.cancel();
    _debounce = Timer(debounce, () => unawaited(sync(plants)));
  }

  /// Brings the scheduled notifications in line with [plants]. Runs one at a
  /// time; never throws. Drops a pending [schedule]: its plants are older.
  Future<void> sync(List<MyPlant> plants) {
    _debounce?.cancel();
    _debounce = null;
    _lastPlants = plants;
    return _queue = _queue.then((_) async {
      if (_disposed || !_ready) return;
      // Permission not read yet (or never readable): the server may still
      // be skipping this phone on the last value it was sent, so leave
      // whatever is scheduled alone until there is a real answer.
      if (_pushStatus.value.permission == PushPermission.unknown) return;
      try {
        await _sync(plants);
      } catch (e) {
        if (kDebugMode) debugPrint('[CARE] Reminder sync failed: $e');
      }
    });
  }

  void _onPushStatus() {
    if (_pushStatus.value.permission == PushPermission.unknown) return;
    if (_recompute()) {
      final plants = _lastPlants;
      // Enabled → schedule; disabled → cancel what is scheduled.
      unawaited(sync(plants ?? const []));
    }
  }

  /// The plugin is ready and notification permission is granted.
  bool get _permitted =>
      _ready && _pushStatus.value.permission == PushPermission.granted;

  /// Returns whether [enabled] changed.
  bool _recompute() {
    // Unknown is not "denied": keep the last value rather than flip it.
    if (_pushStatus.value.permission == PushPermission.unknown) return false;
    final next = _permitted && !_overCap;
    if (next == _enabledFlag.value) return false;
    _enabledFlag.value = next;
    return true;
  }

  bool _owns(PendingNotificationRequest p) {
    final payload = p.payload;
    if (payload == null || !payload.startsWith(careReminderRoutePrefix)) {
      return false;
    }
    final uuid = payload.substring(careReminderRoutePrefix.length);
    return CareType.values.any((t) => careReminderId(uuid, t) == p.id);
  }

  Future<void> _sync(List<MyPlant> plants) async {
    final owned = {
      for (final p in await _notifications.pending())
        if (_owns(p)) p.id,
    };
    final log = await _log.load();
    final before = {...log};
    final wasEnabled = enabled;
    var changed = false;

    final wanted = <int, _Reminder>{};
    final keep = <int>{};
    // [_permitted], not [enabled]: a sync over the cap turns [enabled] off,
    // and the next one must still count to turn it back on.
    if (_permitted && plants.isNotEmpty) {
      final loc = _location();
      final now = tz.TZDateTime.from(_clock(), loc);
      final today = DateTime.utc(now.year, now.month, now.day);
      log.removeWhere((k) => _dayOf(k)?.isBefore(today) ?? true);

      for (final plant in plants) {
        if (!plant.care.remindersEnabled) continue;
        for (final task in plant.nextTasks) {
          if (task.awaitingServer) continue;
          final due = tz.TZDateTime.from(task.due, loc);
          final day = DateTime.utc(due.year, due.month, due.day);
          if (day.isBefore(today)) continue; // overdue: the list covers it
          final id = careReminderId(plant.uuid, task.type);
          final earlier = wanted[id];
          if (earlier != null && !earlier.day.isAfter(day)) continue;
          final key = '$id@${_ymd(day)}';
          var at = tz.TZDateTime(loc, due.year, due.month, due.day, 9);
          if (!at.isAfter(now)) {
            // Today, after 09:00. Already scheduled for this date (it fired,
            // or is pending): leave it. Otherwise in a minute.
            if (log.contains(key)) {
              keep.add(id);
              wanted.remove(id);
              continue;
            }
            at = now.add(const Duration(minutes: 1));
          }
          keep.remove(id);
          wanted[id] = _Reminder(
            id: id,
            day: day,
            key: key,
            at: at,
            title: _title(task.type, plant),
            payload: '$careReminderRoutePrefix${plant.uuid}',
          );
        }
      }
    }

    // Over the iOS cap some would be dropped silently while the server
    // skips this phone: schedule none and report local reminders off.
    _overCap = wanted.length + keep.length > careReminderPendingCap;
    if (_overCap) {
      wanted.clear();
      keep.clear();
    }
    _recompute();

    for (final id in owned) {
      if (wanted.containsKey(id) || keep.contains(id)) continue;
      await _notifications.cancel(id);
      changed = true;
      _scheduled.remove(id);
      log.removeWhere((k) => k.startsWith('$id@'));
    }
    for (final r in wanted.values) {
      final signature = '${r.at.millisecondsSinceEpoch}|${r.title}';
      if (owned.contains(r.id) && _scheduled[r.id] == signature) {
        continue; // already pending as wanted
      }
      await _notifications.schedule(
        id: r.id,
        title: r.title,
        body: 'Tap to log it.',
        payload: r.payload,
        at: r.at,
      );
      _scheduled[r.id] = signature;
      changed = true;
      // Recorded per due date, so once its 09:00 has passed (fired while
      // the app was closed, say) a later sync never adds a second one.
      log.add(r.key);
    }
    if (!setEquals(log, before)) await _log.save(log);
    if (changed && wasEnabled && enabled) _onResynced?.call();
  }

  static String _title(CareType type, MyPlant plant) {
    final name = plant.commonName.isNotEmpty
        ? plant.commonName
        : plant.scientificName.isNotEmpty
        ? plant.scientificName
        : 'your plant';
    return switch (type) {
      CareType.watering => 'Time to water $name',
      CareType.fertilizing => 'Time to fertilize $name',
    };
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static DateTime? _dayOf(String key) {
    final at = key.indexOf('@');
    if (at < 0) return null;
    final parsed = DateTime.tryParse(key.substring(at + 1));
    return parsed == null
        ? null
        : DateTime.utc(parsed.year, parsed.month, parsed.day);
  }

  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _pushStatus.removeListener(_onPushStatus);
    if (_ownsFlag) _enabledFlag.dispose();
  }
}

class _Reminder {
  const _Reminder({
    required this.id,
    required this.day,
    required this.key,
    required this.at,
    required this.title,
    required this.payload,
  });

  final int id;
  final DateTime day;
  final String key;
  final tz.TZDateTime at;
  final String title;
  final String payload;
}

final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// The route a care reminder's payload opens: its plant when the payload
/// is `/my-plants/<uuid>`, otherwise the My Plants list.
String careReminderRoute(String? payload) =>
    payload != null && payload.startsWith(careReminderRoutePrefix)
    ? careRouteForPlant(payload.substring(careReminderRoutePrefix.length))
    : _myPlantsRoute;

/// The route a care reminder opens for [plantUuid]: `/my-plants/<uuid>` when
/// it is a well-formed UUID (lower-cased), otherwise the My Plants list. The
/// local notification payload and the FCM care push share it.
String careRouteForPlant(Object? plantUuid) =>
    plantUuid is String && _uuidPattern.hasMatch(plantUuid)
    ? '$careReminderRoutePrefix${plantUuid.toLowerCase()}'
    : _myPlantsRoute;

/// Routes a care reminder tap. A cold-start tap first waits for the
/// session restore, or the router's login redirect (and the splash's own
/// `go(home)`) would take it over, as `PushMessageRouterService` does for
/// a care push.
class CareReminderTaps {
  CareReminderTaps({required this.go, this.awaitAuthRestore});

  final void Function(String route) go;
  final Future<void> Function()? awaitAuthRestore;

  Future<void> handle(String? payload, {bool coldStart = false}) async {
    final wait = awaitAuthRestore;
    if (coldStart && wait != null) {
      try {
        await wait();
      } catch (_) {
        // Route anyway; the login redirect then applies.
      }
    }
    go(careReminderRoute(payload));
  }
}
