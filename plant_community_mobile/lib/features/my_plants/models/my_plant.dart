import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../my_plants_constants.dart';

/// One plant of My Plants, parsed from its Firestore mirror document
/// (`users/{uid}/my_plants/{uuid}`). The document is the server's
/// `MyPlantDetailSerializer` output plus `schema` and `mirrored_at`; dates
/// are ISO-8601 strings with an offset and are kept as parsed (UTC).
@immutable
class MyPlant {
  const MyPlant({
    required this.uuid,
    required this.commonName,
    required this.scientificName,
    this.photoUrl,
    required this.health,
    this.nextTasks = const [],
    this.addedAt,
    this.notes = '',
    required this.care,
    this.conditions,
    this.recentCare = const [],
    this.healthHistory = const [],
    this.pendingRescans = const [],
    this.mirroredAt,
    this.appliedActions = const [],
  });

  /// Parses mirror document [id]. Missing optional keys get empty values. A
  /// `schema` other than [myPlantsMirrorSchema] is logged and parsed anyway.
  factory MyPlant.fromMirror(String id, Map<String, dynamic> data) {
    final schema = data['schema'];
    if (kDebugMode && schema != myPlantsMirrorSchema) {
      debugPrint('[MY_PLANTS] Mirror doc $id has schema $schema; parsing it');
    }
    return MyPlant(
      uuid: _string(data['uuid']).isEmpty ? id : _string(data['uuid']),
      commonName: _string(data['common_name']),
      scientificName: _string(data['scientific_name']),
      photoUrl: _stringOrNull(data['photo_url']),
      health: MyPlantHealth.fromJson(_map(data['health'])),
      nextTasks: _list(data['next_tasks'], NextTask.fromJson),
      addedAt: _date(data['added_at']),
      notes: _string(data['notes']),
      care: CareSettings.fromJson(_map(data['care'])),
      conditions: data['conditions'] is Map
          ? Conditions.fromJson(_map(data['conditions']))
          : null,
      recentCare: _list(data['recent_care'], CareEntry.fromJson),
      healthHistory: _list(data['health_history'], HealthEntry.fromJson),
      pendingRescans: _list(data['pending_rescans'], PendingRescan.fromJson),
      mirroredAt: _date(data['mirrored_at']),
      appliedActions: _ids(data['applied_actions']),
    );
  }

  final String uuid;
  final String commonName;
  final String scientificName;

  /// Absolute in production; a bare path in dev (`API_PUBLIC_URL` unset),
  /// which the screen resolves against the API origin.
  final String? photoUrl;
  final MyPlantHealth health;

  /// The soonest pending task of each type.
  final List<NextTask> nextTasks;
  final DateTime? addedAt;
  final String notes;
  final CareSettings care;

  /// The species' preferred conditions; null when no care profile is known.
  final Conditions? conditions;

  /// Newest first.
  final List<CareEntry> recentCare;

  /// Newest first.
  final List<HealthEntry> healthHistory;
  final List<PendingRescan> pendingRescans;

  /// When the server built this document (server clock).
  final DateTime? mirroredAt;

  /// Ids of the user's outbox actions applied in the last few minutes; this
  /// document already shows every one of them. The same list is on every
  /// plant's document from one rebuild.
  final List<String> appliedActions;

  /// This plant's pending task of [taskType], if any.
  NextTask? nextTaskOf(String taskType) {
    for (final t in nextTasks) {
      if (t.taskType == taskType) return t;
    }
    return null;
  }

  /// The newest log of [activityType], if any.
  CareEntry? lastLogOf(String activityType) {
    for (final e in recentCare) {
      if (e.activityType == activityType) return e;
    }
    return null;
  }

  MyPlant copyWith({
    String? commonName,
    String? notes,
    MyPlantHealth? health,
    List<NextTask>? nextTasks,
    CareSettings? care,
    List<CareEntry>? recentCare,
    List<HealthEntry>? healthHistory,
    List<PendingRescan>? pendingRescans,
  }) => MyPlant(
    uuid: uuid,
    commonName: commonName ?? this.commonName,
    scientificName: scientificName,
    photoUrl: photoUrl,
    health: health ?? this.health,
    nextTasks: nextTasks ?? this.nextTasks,
    addedAt: addedAt,
    notes: notes ?? this.notes,
    care: care ?? this.care,
    conditions: conditions,
    recentCare: recentCare ?? this.recentCare,
    healthHistory: healthHistory ?? this.healthHistory,
    pendingRescans: pendingRescans ?? this.pendingRescans,
    mirroredAt: mirroredAt,
    appliedActions: appliedActions,
  );
}

@immutable
class MyPlantHealth {
  const MyPlantHealth({
    required this.status,
    required this.label,
    required this.source,
    this.summary = '',
    this.updatedAt,
  });

  factory MyPlantHealth.fromJson(Map<String, dynamic> j) => MyPlantHealth(
    status: _string(j['status']),
    label: _string(j['label']),
    source: _string(j['source']),
    summary: _string(j['summary']),
    updatedAt: _date(j['updated_at']),
  );

  final String status;
  final String label;

  /// `default`, `scan` or `manual`.
  final String source;
  final String summary;
  final DateTime? updatedAt;
}

@immutable
class NextTask {
  const NextTask({
    required this.taskType,
    required this.scheduledDate,
    this.uuid,
  });

  static NextTask? fromJson(Map<String, dynamic> j) {
    final date = _date(j['scheduled_date']);
    final type = _string(j['task_type']);
    if (date == null || type.isEmpty) return null;
    final uuid = _string(j['uuid']);
    return NextTask(
      taskType: type,
      scheduledDate: date,
      uuid: uuid.isEmpty ? null : uuid,
    );
  }

  /// The CareTask's uuid, which a local reminder is claimed by. Null on a
  /// mirror doc from before it was written, and on a pending overlay's
  /// predicted task: such a task is reminded about but never claimed.
  final String? uuid;
  final String taskType;
  final DateTime scheduledDate;
}

@immutable
class CareSettings {
  const CareSettings({
    this.wateringDays,
    this.fertilizingDays,
    this.remindersEnabled = true,
    this.editedByOwner = false,
    this.suggested,
  });

  factory CareSettings.fromJson(Map<String, dynamic> j) => CareSettings(
    wateringDays: _int(j['watering_days']),
    fertilizingDays: _int(j['fertilizing_days']),
    remindersEnabled: j['reminders_enabled'] is bool
        ? j['reminders_enabled'] as bool
        : true,
    editedByOwner: j['edited_by_owner'] == true,
    suggested: j['suggested'] is Map
        ? CareSuggestion.fromJson(_map(j['suggested']))
        : null,
  );

  final int? wateringDays;
  final int? fertilizingDays;
  final bool remindersEnabled;
  final bool editedByOwner;

  /// The species care profile's intervals; null without a profile.
  final CareSuggestion? suggested;

  CareSettings copyWith({
    int? wateringDays,
    int? fertilizingDays,
    bool clearFertilizingDays = false,
    bool? remindersEnabled,
    bool? editedByOwner,
  }) => CareSettings(
    wateringDays: wateringDays ?? this.wateringDays,
    fertilizingDays: clearFertilizingDays
        ? null
        : fertilizingDays ?? this.fertilizingDays,
    remindersEnabled: remindersEnabled ?? this.remindersEnabled,
    editedByOwner: editedByOwner ?? this.editedByOwner,
    suggested: suggested,
  );
}

@immutable
class CareSuggestion {
  const CareSuggestion({required this.wateringDays, this.fertilizingDays});

  factory CareSuggestion.fromJson(Map<String, dynamic> j) => CareSuggestion(
    wateringDays: _int(j['watering_days']) ?? 0,
    fertilizingDays: _int(j['fertilizing_days']),
  );

  final int wateringDays;
  final int? fertilizingDays;
}

@immutable
class Conditions {
  const Conditions({
    this.light = '',
    this.tempMinC,
    this.tempMaxC,
    this.humidityMin,
    this.humidityMax,
  });

  factory Conditions.fromJson(Map<String, dynamic> j) => Conditions(
    light: _string(j['light']),
    tempMinC: _int(j['temp_min_c']),
    tempMaxC: _int(j['temp_max_c']),
    humidityMin: _int(j['humidity_min']),
    humidityMax: _int(j['humidity_max']),
  );

  final String light;
  final int? tempMinC;
  final int? tempMaxC;
  final int? humidityMin;
  final int? humidityMax;
}

@immutable
class CareEntry {
  const CareEntry({
    required this.uuid,
    required this.activityType,
    this.notes = '',
    required this.logDate,
  });

  static CareEntry? fromJson(Map<String, dynamic> j) {
    final date = _date(j['log_date']);
    if (date == null) return null;
    return CareEntry(
      uuid: _string(j['uuid']),
      activityType: _string(j['activity_type']),
      notes: _string(j['notes']),
      logDate: date,
    );
  }

  final String uuid;

  /// `watering`, `fertilizing`, `observation` (a hand health edit) or any
  /// other `CareLog.activity_type`.
  final String activityType;
  final String notes;
  final DateTime logDate;
}

@immutable
class HealthEntry {
  const HealthEntry({
    this.scanUuid,
    this.at,
    required this.status,
    required this.label,
    this.summary = '',
    required this.source,
  });

  static HealthEntry? fromJson(Map<String, dynamic> j) => HealthEntry(
    scanUuid: _stringOrNull(j['scan_uuid']),
    at: _date(j['finished_at']),
    status: _string(j['status']),
    label: _string(j['label']).isNotEmpty
        ? _string(j['label'])
        : _labelFromStatus(_string(j['status'])),
    summary: _string(j['summary']),
    source: _string(j['source']),
  );

  /// Null for a hand edit.
  final String? scanUuid;

  /// When this became the plant's health (`finished_at`).
  final DateTime? at;
  final String status;

  /// The status in words (`HEALTH_LABELS_MY_PLANTS` on the server).
  final String label;
  final String summary;

  /// `scan` or `manual`.
  final String source;
}

@immutable
class PendingRescan {
  const PendingRescan({required this.scanUuid, this.createdAt});

  static PendingRescan? fromJson(Map<String, dynamic> j) {
    final id = _string(j['scan_uuid']);
    if (id.isEmpty) return null;
    return PendingRescan(scanUuid: id, createdAt: _date(j['created_at']));
  }

  final String scanUuid;
  final DateTime? createdAt;
}

// ------------------------------------------------------------------ day maths

/// Whole calendar days from [now]'s local date to [due]'s local date:
/// 0 is today, negative is late. Never 24-hour spans, so a task due at 23:30
/// is "today" until midnight, and DST changes don't lose a day.
int daysUntil(DateTime due, DateTime now) {
  final d = due.toLocal();
  final n = now.toLocal();
  return DateTime.utc(
    d.year,
    d.month,
    d.day,
  ).difference(DateTime.utc(n.year, n.month, n.day)).inDays;
}

/// "Today", "1 day late", "N days late", "Tomorrow" or "In N days".
String dueLabel(DateTime due, DateTime now) {
  final days = daysUntil(due, now);
  if (days == 0) return 'Today';
  if (days == -1) return '1 day late';
  if (days < 0) return '${-days} days late';
  if (days == 1) return 'Tomorrow';
  return 'In $days days';
}

/// The server's next occurrence after a log: the later of [due] and
/// [loggedAt], plus [intervalDays] (`CareTask._create_next_occurrence`), so
/// an early log never pulls the next one earlier.
DateTime nextAfterLog(DateTime due, DateTime loggedAt, int intervalDays) {
  final base = due.isAfter(loggedAt) ? due : loggedAt;
  return base.add(Duration(days: intervalDays));
}

/// "Dec 3": a date as the plant card shows it, in local time.
String shortDate(DateTime at) => DateFormat('MMM d').format(at.toLocal());

// ------------------------------------------------------------------- parsing

/// A label for a history entry mirrored before entries carried one:
/// `pest_damage` reads "Pest damage".
String _labelFromStatus(String status) {
  if (status.isEmpty) return '';
  final words = status.replaceAll('_', ' ');
  return words[0].toUpperCase() + words.substring(1);
}

String _string(Object? v) => v is String ? v : '';

String? _stringOrNull(Object? v) => v is String && v.isNotEmpty ? v : null;

int? _int(Object? v) => v is int ? v : (v is num ? v.toInt() : null);

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;

Map<String, dynamic> _map(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : const <String, dynamic>{};

List<T> _list<T>(Object? v, T? Function(Map<String, dynamic>) parse) {
  if (v is! List) return const [];
  return [
    for (final item in v)
      if (item is Map) ?parse(Map<String, dynamic>.from(item)),
  ];
}

List<String> _ids(Object? raw) => raw is List
    ? [
        for (final v in raw)
          if (v is String) v,
      ]
    : const [];

// ------------------------------------------------------------------- photos

/// A mirror `photo_url` made loadable: an absolute URL as is, a bare path
/// (dev, where `API_PUBLIC_URL` is unset) resolved against the origin of
/// [apiBaseUrl]. Null for a missing or unusable value.
String? resolvePlantPhotoUrl(String? url, String apiBaseUrl) {
  if (url == null || url.isEmpty) return null;
  final parsed = Uri.tryParse(url);
  if (parsed == null) return null;
  if (parsed.hasScheme) return url;
  if (!url.startsWith('/')) return null;
  final base = Uri.tryParse(apiBaseUrl);
  if (base == null || !base.hasScheme || base.host.isEmpty) return null;
  return base.resolve(url).toString();
}
