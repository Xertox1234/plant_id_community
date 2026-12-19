import 'package:plant_community_mobile/features/my_plants/data/my_plants_view.dart';
import 'package:plant_community_mobile/features/my_plants/models/my_plant.dart';

/// A plant for Home's tests. [status] also gives the health label.
MyPlant plant(
  String uuid, {
  String common = '',
  String latin = '',
  String? photoUrl,
  String status = 'healthy',
  String source = 'default',
  String summary = '',
  DateTime? healthAt,
  int? wateringDays,
  List<NextTask> tasks = const [],
  List<PendingRescan> rescans = const [],
}) => MyPlant(
  uuid: uuid,
  commonName: common,
  scientificName: latin,
  photoUrl: photoUrl,
  health: MyPlantHealth(
    status: status,
    label: _labelOf(status),
    source: source,
    summary: summary,
    updatedAt: healthAt,
  ),
  nextTasks: tasks,
  care: CareSettings(wateringDays: wateringDays),
  pendingRescans: rescans,
);

String _labelOf(String status) {
  final words = status.replaceAll('_', ' ');
  return words.isEmpty ? '' : words[0].toUpperCase() + words.substring(1);
}

NextTask water(DateTime at) =>
    NextTask(taskType: 'watering', scheduledDate: at);

NextTask feed(DateTime at) =>
    NextTask(taskType: 'fertilizing', scheduledDate: at);

/// A view of [plants] with the day buckets `myPlantsView` builds: due today
/// or late in `dueToday`, 1 to 14 days ahead in `upcoming`, soonest first.
MyPlantsView viewOf(
  List<MyPlant> plants,
  DateTime now, {
  bool loaded = true,
  bool fromCache = false,
  Object? error,
}) {
  final dueToday = <DueCare>[];
  final upcoming = <DueCare>[];
  for (final p in plants) {
    for (final t in p.nextTasks) {
      final days = daysUntil(t.scheduledDate, now);
      if (days <= 0) {
        dueToday.add(DueCare(plant: p, task: t));
      } else if (days <= 14) {
        upcoming.add(DueCare(plant: p, task: t));
      }
    }
  }
  int byDue(DueCare a, DueCare b) =>
      a.task.scheduledDate.compareTo(b.task.scheduledDate);
  dueToday.sort(byDue);
  upcoming.sort(byDue);
  return MyPlantsView(
    plants: plants,
    dueToday: dueToday,
    upcoming: upcoming,
    loaded: loaded,
    isFromCache: fromCache,
    error: error,
  );
}
