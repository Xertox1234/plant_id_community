import 'package:firebase_core/firebase_core.dart';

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

/// "Your 3 plants are on schedule." on a day with nothing due while care
/// is coming; null otherwise. The hero card names what comes next.
String? homeStandfirst(MyPlantsView view) {
  if (view.dueToday.isNotEmpty || view.upcoming.isEmpty) return null;
  final count = view.plants.length;
  return count == 1
      ? 'Your plant is on schedule.'
      : 'Your $count plants are on schedule.';
}

/// Each plant's next care, soonest first, for Home's swipeable hero on a
/// day with nothing due. At most eight: past that it is a list, and My
/// Plants is the list.
List<DueCare> homeUpNext(MyPlantsView view) {
  if (view.dueToday.isNotEmpty) return const [];
  final seen = <String>{};
  return [
    for (final d in view.upcoming)
      if (seen.add(d.plant.uuid)) d,
  ].take(8).toList();
}

/// The care that comes next, for Home's hero on a day with nothing due.
DueCare? homeNextUp(MyPlantsView view) =>
    view.dueToday.isEmpty ? view.upcoming.firstOrNull : null;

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

/// The soonest four tasks of the next seven days, without [except] (the
/// one the hero already shows).
List<DueCare> weekRows(MyPlantsView view, DateTime now, {DueCare? except}) => [
  for (final d in view.upcoming)
    if (!identical(d, except) && daysUntil(d.task.scheduledDate, now) <= 7) d,
].take(4).toList();
