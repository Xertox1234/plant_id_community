import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../services/auth_service.dart';
import '../models/my_plant.dart';
import 'my_plants_mirror.dart';
import 'my_plants_outbox.dart';
import 'pending_actions.dart';

part 'my_plants_view.g.dart';

/// A plant's pending watering or fertilizing task.
@immutable
class DueCare {
  const DueCare({required this.plant, required this.task});

  final MyPlant plant;
  final NextTask task;
}

/// A care log of a plant.
@immutable
class DoneCare {
  const DoneCare({required this.plant, required this.entry});

  final MyPlant plant;
  final CareEntry entry;
}

/// What My Plants shows: the mirror with every pending action laid over it.
@immutable
class MyPlantsView {
  const MyPlantsView({
    this.plants = const [],
    this.dueToday = const [],
    this.upcoming = const [],
    this.doneRecently = const [],
    this.isFromCache = false,
    this.syncing = false,
    this.rejections = const [],
    this.loaded = false,
    this.error,
  });

  /// Oldest added first.
  final List<MyPlant> plants;

  /// Watering and fertilizing due today or late, oldest first.
  final List<DueCare> dueToday;

  /// Due in 1 to 14 days, soonest first.
  final List<DueCare> upcoming;

  /// Every watering and fertilizing `recentCare` entry of the last 7 days,
  /// newest first.
  final List<DoneCare> doneRecently;
  final bool isFromCache;

  /// True while any action is held or not yet shown by the mirror.
  final bool syncing;

  /// Notices not yet dismissed (`MyPlantsOutbox.dismissRejection`).
  final List<RejectionNotice> rejections;

  /// False until the first mirror snapshot (or with no signed-in user).
  final bool loaded;

  /// The mirror stream's error, if it failed.
  final Object? error;

  MyPlant? plantById(String uuid) {
    for (final p in plants) {
      if (p.uuid == uuid) return p;
    }
    return null;
  }
}

const _careTypes = {'watering', 'fertilizing'};

@riverpod
MyPlantsView myPlantsView(Ref ref) {
  final uid = ref.watch(currentUserIdProvider);
  if (uid == null) return const MyPlantsView();
  // Built here so its lifecycle and reconnect flushes run while My Plants
  // is on screen.
  ref.watch(myPlantsOutboxProvider);
  final mirror = ref.watch(myPlantsMirrorProvider(uid));
  final pending = ref.watch(myPlantsPendingProvider);
  final now = ref.watch(myPlantsClockProvider)();
  final snapshot = mirror.value;

  final plants = overlay(snapshot?.plants ?? const [], pending.overlays, now)
    ..sort((a, b) {
      final x = a.addedAt, y = b.addedAt;
      if (x == null || y == null) return x == null ? (y == null ? 0 : 1) : -1;
      return x.compareTo(y);
    });

  final dueToday = <DueCare>[];
  final upcoming = <DueCare>[];
  final done = <DoneCare>[];
  for (final plant in plants) {
    for (final task in plant.nextTasks) {
      if (!_careTypes.contains(task.taskType)) continue;
      final days = daysUntil(task.scheduledDate, now);
      if (days <= 0) {
        dueToday.add(DueCare(plant: plant, task: task));
      } else if (days <= 14) {
        upcoming.add(DueCare(plant: plant, task: task));
      }
    }
    for (final entry in plant.recentCare) {
      // Watering and fertilizing only: a `health:<status>` observation is
      // a care log too, but it is not care the owner did.
      if (!_careTypes.contains(entry.activityType)) continue;
      if (now.difference(entry.logDate) <= const Duration(days: 7)) {
        done.add(DoneCare(plant: plant, entry: entry));
      }
    }
  }
  int byDue(DueCare a, DueCare b) =>
      a.task.scheduledDate.compareTo(b.task.scheduledDate);
  dueToday.sort(byDue);
  upcoming.sort(byDue);
  done.sort((a, b) => b.entry.logDate.compareTo(a.entry.logDate));

  return MyPlantsView(
    plants: plants,
    dueToday: dueToday,
    upcoming: upcoming,
    doneRecently: done,
    isFromCache: snapshot?.isFromCache ?? false,
    syncing: pending.syncing,
    rejections: pending.rejections,
    loaded: snapshot != null,
    error: mirror.hasError ? mirror.error : null,
  );
}
