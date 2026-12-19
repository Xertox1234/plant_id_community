import '../models/my_plant.dart';
import 'my_plants_repository.dart';

/// The label the server gives each hand-set health status
/// (`HEALTH_LABELS_MY_PLANTS` in `garden_calendar/constants.py`).
const _healthLabels = {
  'thriving': 'Thriving',
  'healthy': 'Healthy',
  'fair': 'Needs attention',
  'struggling': 'Struggling',
};

/// Actions the server has not applied or rejected yet, oldest first.
List<ActionDoc> pendingActions(List<ActionDoc> actions) {
  final pending = [
    for (final a in actions)
      if (a.status == null) a,
  ];
  final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  // A doc without a client_ts never passes the rules; sorted first if seen.
  pending.sort((a, b) => (a.clientTs ?? epoch).compareTo(b.clientTs ?? epoch));
  return pending;
}

/// What the phone shows: the server's [mirror] with the not-yet-applied
/// actions laid over it in the order they were made. Processed actions
/// (any `status`) are ignored; the mirror already reflects them.
///
/// `log_care` never guesses the next date (the server decides it): it only
/// marks that task type [NextTask.awaitingServer].
List<MyPlant> applyPending(List<MyPlant> mirror, List<ActionDoc> actions) {
  final plants = {for (final p in mirror) p.uuid: p};
  for (final action in pendingActions(actions)) {
    final uuid = action.payload['plant'];
    if (uuid is! String) continue;
    final plant = plants[uuid];
    if (plant == null) continue;
    if (action.type == 'remove') {
      plants.remove(uuid);
      continue;
    }
    final changed = _apply(plant, action);
    if (changed != null) plants[uuid] = changed;
  }
  // Map keeps insertion order, so the mirror's order survives.
  return plants.values.toList();
}

MyPlant? _apply(MyPlant plant, ActionDoc action) {
  final p = action.payload;
  switch (action.type) {
    case 'set_health':
      final status = p['status'];
      if (status is! String) return null;
      return plant.copyWith(
        health: plant.health.copyWith(
          status: status,
          label: _healthLabels[status] ?? plant.health.label,
          source: 'manual',
          updatedAt: action.clientTs,
        ),
      );
    case 'edit':
      return plant.copyWith(
        commonName: p['common_name'] is String
            ? p['common_name'] as String
            : null,
        notes: p['notes'] is String ? p['notes'] as String : null,
      );
    case 'set_schedule':
      return _schedule(plant, p);
    case 'log_care':
      final type = CareType.values
          .where((t) => t.name == p['activity'])
          .firstOrNull;
      if (type == null) return null;
      return plant.copyWith(
        nextTasks: [
          for (final t in plant.nextTasks)
            t.type == type ? t.copyWith(awaitingServer: true) : t,
        ],
        recentCare: [
          CareEntry(
            uuid: action.id,
            activity: type.name,
            notes: '',
            at: action.clientTs,
            pending: true,
          ),
          ...plant.recentCare,
        ],
      );
    default:
      return null;
  }
}

MyPlant _schedule(MyPlant plant, Map<String, dynamic> p) {
  final c = plant.care;
  final watering = p['watering_days'] is num
      ? (p['watering_days'] as num).toInt()
      : c.wateringDays;
  final rawFeed = p['fertilizing_days'];
  final endsFeeding = rawFeed is num && rawFeed.toInt() == 0;
  final feeding = endsFeeding
      ? null
      : rawFeed is num
      ? rawFeed.toInt()
      : c.fertilizingDays;
  final care = CareSettings(
    wateringDays: watering,
    fertilizingDays: feeding,
    remindersEnabled: p['reminders_enabled'] is bool
        ? p['reminders_enabled'] as bool
        : c.remindersEnabled,
    editedByOwner: true,
    suggestedWatering: c.suggestedWatering,
    suggestedFertilizing: c.suggestedFertilizing,
  );
  return plant.copyWith(
    care: care,
    nextTasks: endsFeeding
        ? [
            for (final t in plant.nextTasks)
              if (t.type != CareType.fertilizing) t,
          ]
        : null,
  );
}

/// Scans kept on this phone whose keep the server has not applied yet; the
/// New scans strip hides them.
Set<String> pendingKeptScans(List<ActionDoc> actions) => {
  for (final a in actions)
    if (a.status == null &&
        a.type == 'keep_scan' &&
        a.payload['scan'] is String)
      a.payload['scan'] as String,
};

/// One care task due today or earlier. [lateDays] is whole local days late
/// (0 = due today).
class DueItem {
  const DueItem({
    required this.plant,
    required this.task,
    required this.lateDays,
  });

  final MyPlant plant;
  final NextTask task;
  final int lateDays;
}

int _localDay(DateTime t) {
  final l = t.toLocal();
  // Counted in UTC so a DST change never shortens a day.
  return DateTime.utc(l.year, l.month, l.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;
}

/// Whole local days from [now]'s day to [due]'s: 0 = today, negative = late.
int dayOffset(DateTime due, DateTime now) => _localDay(due) - _localDay(now);

/// Tasks whose due date falls on [now]'s local day or earlier, most late
/// first. Tasks awaiting the server (just logged) are left out unless
/// [includeAwaiting].
List<DueItem> dueCareFor(
  List<MyPlant> plants,
  DateTime now, {
  bool includeAwaiting = false,
}) {
  final items = <DueItem>[
    for (final plant in plants)
      for (final task in plant.nextTasks)
        if ((includeAwaiting || !task.awaitingServer) &&
            dayOffset(task.due, now) <= 0)
          DueItem(
            plant: plant,
            task: task,
            lateDays: -dayOffset(task.due, now),
          ),
  ];
  // List.sort is not stable; fall back to the plants' own order.
  final order = {for (final (i, p) in plants.indexed) p.uuid: i};
  items.sort((a, b) {
    final byLate = b.lateDays.compareTo(a.lateDays);
    if (byLate != 0) return byLate;
    return order[a.plant.uuid]!.compareTo(order[b.plant.uuid]!);
  });
  return items;
}

class _Held {
  _Held(this.action, this.heldAt, this.baseline);

  final ActionDoc action;
  final DateTime heldAt;

  /// The plant's `mirroredAt` when the hold began; a different value means
  /// the mirror has been rebuilt since the server applied the action.
  final DateTime? baseline;
}

/// Bridges the gap between "the server applied an action" and "the mirror
/// shows it". The server deletes an applied action doc at once but rebuilds
/// the mirror a few seconds later (debounced), so dropping the action from
/// the overlay right away would flash the old state back (a removed plant
/// reappears, a watered task is due again).
///
/// A doc that had no status and is gone from a server (non-cache) outbox
/// snapshot, or now reads `applied`, is held and kept in the overlay until,
/// per plant: a `remove`'s plant is absent from a server mirror snapshot;
/// any other action's plant has a new `mirroredAt` (compared with the value
/// when the hold began, never the device clock); or [cap] has passed (the
/// only release for `keep_scan`). A rejected doc is never held.
class AppliedActionHolder {
  static const cap = Duration(seconds: 30);

  /// Docs last seen without a status, by id.
  final _pending = <String, ActionDoc>{};
  final _held = <String, _Held>{};

  void clear() {
    _pending.clear();
    _held.clear();
  }

  void onActions(ActionsSnapshot snap, List<MyPlant> mirror, DateTime now) {
    final current = {for (final a in snap.actions) a.id: a};
    for (final a in snap.actions) {
      if (a.status == null) _pending[a.id] = a;
    }
    // A cache snapshot can omit a doc the server still holds: no proof.
    if (snap.fromCache) return;
    for (final id in _pending.keys.toList()) {
      final doc = current[id];
      if (doc != null && doc.status == null) continue;
      final action = _pending.remove(id)!;
      if (doc != null && doc.status != 'applied') continue; // rejected
      final uuid = action.payload['plant'];
      final plant = mirror.where((p) => p.uuid == uuid).firstOrNull;
      _held[id] = _Held(action, now, plant?.mirroredAt);
    }
  }

  void release(MirrorSnapshot mirror, DateTime now) {
    final plants = {for (final p in mirror.plants) p.uuid: p};
    _held.removeWhere((_, h) {
      if (!now.isBefore(h.heldAt.add(cap))) return true;
      final uuid = h.action.payload['plant'];
      if (uuid is! String) return false; // keep_scan: the cap only
      final plant = plants[uuid];
      if (plant == null) return !mirror.fromCache;
      if (h.action.type == 'remove') return false;
      return plant.mirroredAt != h.baseline;
    });
  }

  /// The held actions as pending ones (no status), oldest first.
  List<ActionDoc> get held => pendingActions([
    for (final h in _held.values)
      ActionDoc(
        id: h.action.id,
        type: h.action.type,
        payload: h.action.payload,
        clientTs: h.action.clientTs,
        pendingWrite: false,
      ),
  ]);

  /// When the oldest hold runs out, or null when nothing is held.
  DateTime? get nextExpiry => _held.values
      .map((h) => h.heldAt.add(cap))
      .fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
}
