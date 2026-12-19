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

/// Tasks whose due date falls on [now]'s local day or earlier, most late
/// first. Tasks awaiting the server (just logged) are left out.
List<DueItem> dueCareFor(List<MyPlant> plants, DateTime now) {
  int localDay(DateTime t) {
    final l = t.toLocal();
    // Counted in UTC so a DST change never shortens a day.
    return DateTime.utc(l.year, l.month, l.day).millisecondsSinceEpoch ~/
        Duration.millisecondsPerDay;
  }

  final today = localDay(now);
  final items = <DueItem>[
    for (final plant in plants)
      for (final task in plant.nextTasks)
        if (!task.awaitingServer && localDay(task.due) <= today)
          DueItem(
            plant: plant,
            task: task,
            lateDays: today - localDay(task.due),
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
