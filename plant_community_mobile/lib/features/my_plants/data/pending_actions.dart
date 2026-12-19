import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../services/auth_service.dart';
import '../../../services/firestore_service.dart';
import '../models/my_plant.dart';
import '../my_plants_constants.dart';
import 'my_plants_mirror.dart';

part 'pending_actions.g.dart';

/// The phone clock My Plants reads. Override in tests.
final myPlantsClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// The preferences store that remembers which rejections were shown.
final myPlantsPrefsProvider = Provider<Future<SharedPreferences>>(
  (ref) => SharedPreferences.getInstance(),
);

// ------------------------------------------------------------------- actions

/// A change the owner makes, queued through the Firestore outbox. Its
/// [type] and [payload] are exactly what the server's action contract takes.
sealed class PlantAction {
  const PlantAction();

  /// The action type string (`log_care`, `set_schedule`, ...).
  String get type;

  /// The payload, with only the keys that are set.
  Map<String, Object> payload();

  /// The plant this action is about; null for [KeepScan].
  String? get plantUuid;

  /// Parses an outbox doc's type and payload; null for an unknown type or a
  /// payload missing a required key.
  static PlantAction? fromDoc(String type, Map<String, dynamic> p) {
    String? s(String k) => p[k] is String ? p[k] as String : null;
    int? i(String k) => p[k] is num ? (p[k] as num).toInt() : null;
    final plant = s('plant');
    switch (type) {
      case 'log_care':
        final activity = s('activity');
        if (plant == null || activity == null) return null;
        return LogCare(plant: plant, activity: activity);
      case 'set_schedule':
        if (plant == null) return null;
        return SetSchedule(
          plant: plant,
          wateringDays: i('watering_days'),
          fertilizingDays: i('fertilizing_days'),
          remindersEnabled: p['reminders_enabled'] is bool
              ? p['reminders_enabled'] as bool
              : null,
        );
      case 'set_health':
        final status = s('status');
        if (plant == null || status == null) return null;
        return SetHealth(plant: plant, status: status);
      case 'edit':
        if (plant == null) return null;
        return EditPlant(
          plant: plant,
          commonName: s('common_name'),
          notes: s('notes'),
        );
      case 'remove':
        if (plant == null) return null;
        return RemovePlant(plant: plant);
      case 'keep_scan':
        final scan = s('scan');
        if (scan == null) return null;
        return KeepScan(scan: scan);
    }
    return null;
  }
}

/// A watering or feeding: `log_care {plant, activity}`.
class LogCare extends PlantAction {
  const LogCare({required this.plant, required this.activity});

  final String plant;

  /// `watering` or `fertilizing`.
  final String activity;

  @override
  String get type => 'log_care';
  @override
  String? get plantUuid => plant;
  @override
  Map<String, Object> payload() => {'plant': plant, 'activity': activity};
}

/// `set_schedule {plant, watering_days?, fertilizing_days?,
/// reminders_enabled?}`. `fertilizingDays: 0` stops feeding.
class SetSchedule extends PlantAction {
  const SetSchedule({
    required this.plant,
    this.wateringDays,
    this.fertilizingDays,
    this.remindersEnabled,
  });

  final String plant;
  final int? wateringDays;
  final int? fertilizingDays;
  final bool? remindersEnabled;

  @override
  String get type => 'set_schedule';
  @override
  String? get plantUuid => plant;
  @override
  Map<String, Object> payload() => {
    'plant': plant,
    'watering_days': ?wateringDays,
    'fertilizing_days': ?fertilizingDays,
    'reminders_enabled': ?remindersEnabled,
  };
}

/// `set_health {plant, status}`, status one of [handHealthLabels]' keys.
class SetHealth extends PlantAction {
  const SetHealth({required this.plant, required this.status});

  final String plant;
  final String status;

  @override
  String get type => 'set_health';
  @override
  String? get plantUuid => plant;
  @override
  Map<String, Object> payload() => {'plant': plant, 'status': status};
}

/// `edit {plant, common_name?, notes?}`. An empty [notes] is set: it clears
/// the notes.
class EditPlant extends PlantAction {
  const EditPlant({required this.plant, this.commonName, this.notes});

  final String plant;
  final String? commonName;
  final String? notes;

  @override
  String get type => 'edit';
  @override
  String? get plantUuid => plant;
  @override
  Map<String, Object> payload() => {
    'plant': plant,
    'common_name': ?commonName,
    'notes': ?notes,
  };
}

/// `remove {plant}`.
class RemovePlant extends PlantAction {
  const RemovePlant({required this.plant});

  final String plant;

  @override
  String get type => 'remove';
  @override
  String? get plantUuid => plant;
  @override
  Map<String, Object> payload() => {'plant': plant};
}

/// `keep_scan {scan}`: keep an undecided scan.
class KeepScan extends PlantAction {
  const KeepScan({required this.scan});

  final String scan;

  @override
  String get type => 'keep_scan';
  @override
  String? get plantUuid => null;
  @override
  Map<String, Object> payload() => {'scan': scan};
}

// ---------------------------------------------------------------- outbox docs

/// One doc of `users/{uid}/my_plants_actions`. [status] and [reason] are set
/// only on a doc the server rejected.
@immutable
class ActionDoc {
  const ActionDoc({
    required this.id,
    required this.type,
    required this.payload,
    this.clientTs,
    this.status,
    this.reason,
  });

  factory ActionDoc.fromFirestore(String id, Map<String, dynamic> data) {
    final ts = data['client_ts'];
    final status = data['status'];
    final reason = data['reason'];
    return ActionDoc(
      id: id,
      type: data['type'] is String ? data['type'] as String : '',
      payload: data['payload'] is Map
          ? Map<String, dynamic>.from(data['payload'] as Map)
          : const {},
      clientTs: ts is Timestamp ? ts.toDate() : null,
      status: status is String ? status : null,
      reason: reason is String ? reason : null,
    );
  }

  final String id;
  final String type;
  final Map<String, dynamic> payload;
  final DateTime? clientTs;
  final String? status;
  final String? reason;
}

/// The signed-in user's own outbox docs, metadata changes included so a
/// local write shows at once.
@riverpod
Stream<List<ActionDoc>> myPlantsActions(Ref ref, String uid) {
  final firestore = ref.watch(firebaseFirestoreProvider);
  return firestore
      .collection('users')
      .doc(uid)
      .collection('my_plants_actions')
      .snapshots(includeMetadataChanges: true)
      .map(
        (snapshot) => [
          for (final doc in snapshot.docs)
            ActionDoc.fromFirestore(doc.id, doc.data()),
        ],
      );
}

// ------------------------------------------------------------------- overlay

/// An action the mirror does not show yet: held in its undo window, written
/// and waiting, or applied by the server and waiting for a mirror rebuild
/// that includes it ([applied]).
@immutable
class PendingOverlay {
  const PendingOverlay({
    required this.id,
    required this.action,
    required this.clientTs,
    this.applied = false,
    this.appliedAt,
  });

  final String id;
  final PlantAction action;
  final DateTime clientTs;

  /// True once the action doc left the outbox without a rejection.
  final bool applied;

  /// Phone time the doc left the outbox, for the [myPlantsAppliedBackstop].
  final DateTime? appliedAt;

  PendingOverlay asApplied(DateTime now) => PendingOverlay(
    id: id,
    action: action,
    clientTs: clientTs,
    applied: true,
    appliedAt: now,
  );

  /// Whether the mirror itself now shows this action, so it must not be laid
  /// over again:
  /// - its id is in some mirror doc's `applied_actions` (the server lists an
  ///   action there only in a rebuild that already includes it), whether or
  ///   not its outbox doc is gone yet;
  /// - or, once [applied], its plant has no mirror doc, or the backstop ran
  ///   out (a mirror that never rebuilds cannot pin the change).
  ///
  /// Nothing here compares a phone time with a server time.
  bool settled(List<MyPlant> mirror, DateTime now) {
    if (mirror.any((p) => p.appliedActions.contains(id))) return true;
    if (!applied) return false;
    final plant = action.plantUuid;
    if (plant != null && _find(mirror, plant) == null) return true;
    final at = appliedAt;
    return at != null && now.difference(at) >= myPlantsAppliedBackstop;
  }
}

/// A rejected (or rules-refused) action, shown to the owner once.
@immutable
class RejectionNotice {
  const RejectionNotice({
    required this.actionId,
    required this.type,
    required this.reason,
  });

  final String actionId;
  final String type;
  final String reason;

  /// The plain-words copy for [reason].
  String get message => rejectionMessage(reason);
}

MyPlant? _find(List<MyPlant> plants, String? uuid) {
  if (uuid == null) return null;
  for (final p in plants) {
    if (p.uuid == uuid) return p;
  }
  return null;
}

/// [mirror] with [pending] applied in `(clientTs, id)` order, predicting what
/// the server will do. Settled applied overlays are skipped.
List<MyPlant> overlay(
  List<MyPlant> mirror,
  List<PendingOverlay> pending,
  DateTime now,
) {
  final ordered = pending.where((p) => !p.settled(mirror, now)).toList()
    ..sort((a, b) {
      final byTime = a.clientTs.compareTo(b.clientTs);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
  var plants = List.of(mirror);
  for (final p in ordered) {
    final action = p.action;
    if (action is RemovePlant) {
      plants = [
        for (final plant in plants)
          if (plant.uuid != action.plant) plant,
      ];
      continue;
    }
    plants = [
      for (final plant in plants) _apply(plant, p.id, action, p.clientTs, now),
    ];
  }
  return plants;
}

MyPlant _apply(
  MyPlant plant,
  String id,
  PlantAction action,
  DateTime at,
  DateTime now,
) {
  switch (action) {
    case KeepScan(:final scan):
      if (!plant.pendingRescans.any((r) => r.scanUuid == scan)) return plant;
      return plant.copyWith(
        pendingRescans: [
          for (final r in plant.pendingRescans)
            if (r.scanUuid != scan) r,
        ],
      );
    case _ when action.plantUuid != plant.uuid:
      return plant;
    case LogCare(:final activity):
      final interval = activity == 'watering'
          ? plant.care.wateringDays
          : plant.care.fertilizingDays;
      return plant.copyWith(
        recentCare: [
          CareEntry(uuid: id, activityType: activity, logDate: at),
          ...plant.recentCare,
        ],
        nextTasks: [
          for (final t in plant.nextTasks)
            if (t.taskType != activity)
              t
            // A task without an interval is a one-off: completing it leaves
            // nothing pending of that type.
            else if (interval != null && interval > 0)
              NextTask(
                taskType: t.taskType,
                scheduledDate: nextAfterLog(t.scheduledDate, at, interval),
              ),
        ],
      );
    case SetSchedule(
      :final wateringDays,
      :final fertilizingDays,
      :final remindersEnabled,
    ):
      final stopFeeding = fertilizingDays == fertilizingDaysOff;
      var tasks = [
        for (final t in plant.nextTasks)
          if (!(stopFeeding && t.taskType == 'fertilizing')) t,
      ];
      for (final (type, days) in [
        ('watering', wateringDays),
        ('fertilizing', stopFeeding ? null : fertilizingDays),
      ]) {
        if (days == null) continue;
        final last = plant.lastLogOf(type);
        if (last == null) continue;
        // The server's `_set_interval`: never re-dated into the past.
        final next = last.logDate.add(Duration(days: days));
        final due = next.isAfter(now) ? next : now;
        tasks = [
          for (final t in tasks)
            if (t.taskType != type) t,
          NextTask(taskType: type, scheduledDate: due),
        ];
      }
      return plant.copyWith(
        nextTasks: tasks,
        care: plant.care.copyWith(
          wateringDays: wateringDays,
          fertilizingDays: stopFeeding ? null : fertilizingDays,
          clearFertilizingDays: stopFeeding,
          remindersEnabled: remindersEnabled,
          editedByOwner: wateringDays != null || fertilizingDays != null
              ? true
              : null,
        ),
      );
    case SetHealth(:final status):
      return plant.copyWith(
        health: MyPlantHealth(
          status: status,
          label: handHealthLabels[status] ?? status,
          source: 'manual',
          updatedAt: at,
        ),
        healthHistory: [
          HealthEntry(
            at: at,
            status: status,
            label: handHealthLabels[status] ?? status,
            source: 'manual',
          ),
          ...plant.healthHistory,
        ],
      );
    case EditPlant(:final commonName, :final notes):
      return plant.copyWith(commonName: commonName, notes: notes);
    case RemovePlant():
      return plant;
  }
}

// ------------------------------------------------------------- pending state

/// What the outbox has not seen land in the mirror yet, and the rejections
/// to show.
@immutable
class PendingState {
  const PendingState({this.overlays = const [], this.rejections = const []});

  final List<PendingOverlay> overlays;

  /// Not yet dismissed, oldest first.
  final List<RejectionNotice> rejections;

  /// True while any action is held, waiting or waiting for its mirror.
  bool get syncing => overlays.isNotEmpty;
}

/// Tracks every action of the signed-in user from the tap until the mirror
/// shows it, so the change never flickers back:
///
/// 1. held in the undo window ([hold]);
/// 2. written but not yet in the outbox stream ([writing]);
/// 3. in the outbox stream with no status;
/// 4. then one of: gone from the stream (applied; kept until its plant's
///    mirror lists its id in `applied_actions`, see
///    [PendingOverlay.settled]), present
///    with a status (rejected: no overlay, one notice), or its `set()`
///    failed ([failed]: no overlay, one notice). A failure retracts an
///    applied record, whichever arrives first.
///
/// Rejected ids the owner dismissed are remembered in [seenRejectionsKey], so
/// a notice is shown until dismissed and never again after, across restarts.
@Riverpod(keepAlive: true)
class MyPlantsPending extends _$MyPlantsPending {
  final Map<String, PendingOverlay> _held = {};
  final Map<String, PendingOverlay> _written = {};
  Map<String, PendingOverlay> _inStream = {};
  final Map<String, PendingOverlay> _applied = {};
  final Map<String, Timer> _backstops = {};
  final Set<String> _failed = {};
  final List<RejectionNotice> _rejections = [];
  List<MyPlant> _mirror = const [];
  List<ActionDoc> _rejectedDocs = const [];
  List<String>? _seen;
  SharedPreferences? _prefs;
  bool _built = false;

  DateTime _now() => ref.read(myPlantsClockProvider)();

  @override
  PendingState build() {
    // A rebuild (another user signed in) reuses this object: start clean.
    _built = false;
    _held.clear();
    _written.clear();
    _inStream = {};
    _applied.clear();
    _failed.clear();
    _rejections.clear();
    _mirror = const [];
    _rejectedDocs = const [];
    _seen = null;
    ref.onDispose(() {
      for (final t in _backstops.values) {
        t.cancel();
      }
      _backstops.clear();
    });
    final uid = ref.watch(currentUserIdProvider);
    if (uid == null) return const PendingState();

    ref.listen(myPlantsMirrorProvider(uid), (_, next) {
      final snap = next.value;
      if (snap != null) _onMirror(snap.plants);
    });
    ref.listen(myPlantsActionsProvider(uid), (_, next) {
      final docs = next.value;
      if (docs != null) _onActions(docs);
    });
    final mirror = ref.read(myPlantsMirrorProvider(uid)).value;
    if (mirror != null) _mirror = mirror.plants;
    final docs = ref.read(myPlantsActionsProvider(uid)).value;
    if (docs != null) _onActions(docs);
    unawaited(_loadSeen());
    _built = true;
    return _compute();
  }

  /// [id] is in its undo window.
  void hold(String id, PlantAction action, DateTime clientTs) {
    _held[id] = PendingOverlay(id: id, action: action, clientTs: clientTs);
    _emit();
  }

  /// [id] was undone in its window.
  void release(String id) {
    if (_held.remove(id) != null) _emit();
  }

  /// [id]'s `set()` has been issued.
  void writing(String id, PlantAction action, DateTime clientTs) {
    _held.remove(id);
    _written[id] = PendingOverlay(id: id, action: action, clientTs: clientTs);
    _emit();
  }

  /// The server acknowledged [id]'s write.
  void acked(String id) {
    if (_failed.contains(id)) return;
    final w = _written.remove(id);
    // Already gone from the stream (or never seen there): the server has
    // the doc and nothing rejected it, so treat it as applied.
    if (w != null && !_inStream.containsKey(id)) _markApplied(w);
    _emit();
  }

  /// [id]'s write was refused (the Firestore rules): no overlay, one notice.
  void failed(String id, String type) {
    _failed.add(id);
    _held.remove(id);
    _written.remove(id);
    _inStream.remove(id);
    _applied.remove(id);
    _backstops.remove(id)?.cancel();
    _rejections.add(
      RejectionNotice(actionId: id, type: type, reason: writeRefusedReason),
    );
    _emit();
  }

  /// The owner has seen the notice for [actionId]. Only now is its id saved
  /// to [seenRejectionsKey]: a notice the app never got to show (killed
  /// first) comes back after a restart.
  void dismissRejection(String actionId) {
    _rejections.removeWhere((n) => n.actionId == actionId);
    final seen = _seen;
    if (seen != null && !seen.contains(actionId)) {
      seen.add(actionId);
      while (seen.length > seenRejectionsCap) {
        seen.removeAt(0);
      }
      unawaited(
        _prefs?.setStringList(seenRejectionsKey, List.of(seen)) ??
            Future<void>.value(),
      );
    }
    _emit();
  }

  void _onMirror(List<MyPlant> plants) {
    _mirror = plants;
    _emit();
  }

  void _onActions(List<ActionDoc> docs) {
    final now = <String, PendingOverlay>{};
    final rejected = <ActionDoc>[];
    for (final d in docs) {
      if (_failed.contains(d.id)) continue;
      if (d.status != null) {
        rejected.add(d);
        continue;
      }
      final action = PlantAction.fromDoc(d.type, d.payload);
      if (action == null) continue;
      now[d.id] = PendingOverlay(
        id: d.id,
        action: action,
        clientTs: d.clientTs ?? DateTime.fromMillisecondsSinceEpoch(0),
      );
    }
    final rejectedIds = {for (final d in rejected) d.id};
    for (final gone in _inStream.values) {
      if (now.containsKey(gone.id) || rejectedIds.contains(gone.id)) continue;
      _markApplied(gone);
    }
    for (final id in [...now.keys, ...rejectedIds]) {
      _written.remove(id);
      _applied.remove(id);
      _backstops.remove(id)?.cancel();
    }
    _inStream = now;
    _rejectedDocs = rejected;
    _noticeRejections();
    _emit();
  }

  void _markApplied(PendingOverlay p) {
    final applied = p.asApplied(_now());
    _applied[p.id] = applied;
    _backstops.remove(p.id)?.cancel();
    _backstops[p.id] = Timer(myPlantsAppliedBackstop, () {
      _backstops.remove(p.id);
      if (_applied.remove(p.id) != null) _emit();
    });
  }

  Future<void> _loadSeen() async {
    try {
      final prefs = await ref.read(myPlantsPrefsProvider);
      if (!ref.mounted) return;
      _prefs = prefs;
      _seen = prefs.getStringList(seenRejectionsKey) ?? <String>[];
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[MY_PLANTS] Seen rejections not loaded: ${e.runtimeType}');
      }
      _seen = <String>[];
    }
    _noticeRejections();
    _emit();
  }

  /// One notice per rejected doc not yet dismissed (and not already listed).
  /// Nothing is saved here; [dismissRejection] saves the id.
  void _noticeRejections() {
    final seen = _seen;
    if (seen == null) return; // after the load
    for (final d in _rejectedDocs) {
      if (seen.contains(d.id)) continue;
      if (_rejections.any((n) => n.actionId == d.id)) continue;
      _rejections.add(
        RejectionNotice(actionId: d.id, type: d.type, reason: d.reason ?? ''),
      );
    }
  }

  void _emit() {
    if (_built && ref.mounted) state = _compute();
  }

  PendingState _compute() {
    final now = _now();
    _applied.removeWhere((id, p) {
      final done = p.settled(_mirror, now);
      if (done) _backstops.remove(id)?.cancel();
      return done;
    });
    final all = <String, PendingOverlay>{
      ..._applied,
      ..._written,
      ..._held,
      ..._inStream,
    };
    // An action the mirror already lists is shown by the mirror, even while
    // its outbox doc (or its write ack) has not caught up: no overlay, and it
    // does not count as syncing.
    return PendingState(
      overlays: List.unmodifiable(
        all.values.where((p) => !p.settled(_mirror, now)),
      ),
      rejections: List.unmodifiable(_rejections),
    );
  }
}
