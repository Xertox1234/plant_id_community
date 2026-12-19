import 'package:firebase_core/firebase_core.dart';
import 'package:intl/intl.dart';

import '../my_plants/data/my_plants_view.dart';
import '../my_plants/models/my_plant.dart';
import '../my_plants/widgets/plant_tile.dart';

/// Which screen the Home tab shows.
enum HomeScreenKind { newUser, loading, loadError, verifyEmail, today }

/// Picks Home's screen. [uid] is the signed-in user (null when signed out).
/// [emptyCacheTimedOut] is true once an empty cached snapshot has been on
/// screen long enough that the server is not going to say otherwise soon.
HomeScreenKind homeScreenKind({
  required String? uid,
  required MyPlantsView view,
  required bool emptyCacheTimedOut,
}) {
  if (uid == null) return HomeScreenKind.newUser;
  if (view.plants.isNotEmpty) return HomeScreenKind.today;
  final error = view.error;
  if (error != null) {
    // firestore.rules refuse a sign-in whose email is not verified.
    return error is FirebaseException && error.code == 'permission-denied'
        ? HomeScreenKind.verifyEmail
        : HomeScreenKind.loadError;
  }
  if (!view.loaded) return HomeScreenKind.loading;
  // A returning user's first snapshot on a new phone is an empty cache read:
  // not yet proof that they have no plants.
  if (view.isFromCache && !emptyCacheTimedOut) return HomeScreenKind.loading;
  return HomeScreenKind.newUser;
}

const _numberWords = [
  'Two',
  'Three',
  'Four',
  'Five',
  'Six',
  'Seven',
  'Eight',
  'Nine',
  'Ten',
];

/// "Monstera needs you today." / "Two plants need you today." / "Nothing to
/// do today." The first word of [displayName] follows the first two forms.
String homeHeadline(MyPlantsView view, {String? displayName}) {
  final plants = <String, MyPlant>{
    for (final d in view.dueToday) d.plant.uuid: d.plant,
  };
  if (plants.isEmpty) return 'Nothing to do today.';
  final count = plants.length;
  final subject = count == 1
      ? '${PlantTile.nameOf(plants.values.first)} needs'
      : '${count <= 10 ? _numberWords[count - 2] : count} plants need';
  final first = (displayName ?? '').trim().split(RegExp(r'\s+')).first;
  return '$subject you today${first.isEmpty ? '' : ', $first'}.';
}

/// "Next up: Fiddle-leaf fig on Tuesday." when nothing is due today and a
/// task is coming; null otherwise.
String? homeStandfirst(MyPlantsView view, DateTime now) {
  if (view.dueToday.isNotEmpty || view.upcoming.isEmpty) return null;
  final next = view.upcoming.first;
  final due = next.task.scheduledDate.toLocal();
  final days = daysUntil(due, now);
  final when = days == 1
      ? 'tomorrow'
      : days < 7
      ? 'on ${DateFormat('EEEE').format(due)}'
      : 'on ${DateFormat('d MMM').format(due)}';
  return 'Next up: ${PlantTile.nameOf(next.plant)} $when.';
}

int _severity(String status) => switch (status) {
  'struggling' || 'dying' || 'dead' => 0,
  'fair' || 'diseased' || 'pest_damage' => 1,
  _ => 2,
};

/// The plant whose health most needs a look, and how many more qualify. A
/// plant qualifies when a scan or its owner set a health that is not well.
/// Worst status first; the later health wins a tie.
({MyPlant plant, int others})? plantNeedingLook(List<MyPlant> plants) {
  final unwell = [
    for (final p in plants)
      if (p.health.source != 'default' &&
          p.health.status != 'thriving' &&
          p.health.status != 'healthy')
        p,
  ];
  if (unwell.isEmpty) return null;
  final epoch = DateTime.fromMillisecondsSinceEpoch(0);
  unwell.sort((a, b) {
    final bySeverity = _severity(
      a.health.status,
    ).compareTo(_severity(b.health.status));
    if (bySeverity != 0) return bySeverity;
    return (b.health.updatedAt ?? epoch).compareTo(a.health.updatedAt ?? epoch);
  });
  return (plant: unwell.first, others: unwell.length - 1);
}

/// The soonest four tasks of the next seven days.
List<DueCare> weekRows(MyPlantsView view, DateTime now) => [
  for (final d in view.upcoming)
    if (daysUntil(d.task.scheduledDate, now) <= 7) d,
].take(4).toList();
