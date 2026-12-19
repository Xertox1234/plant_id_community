import 'package:cloud_firestore/cloud_firestore.dart';

/// Immutable models for the server's Firestore mirror of My Plants
/// (`users/{uid}/my_plants/{plant_uuid}`). Hand-written, no codegen.
///
/// Parsing is forgiving by design: a missing or null field takes a default and
/// an unknown extra field (or a newer `schema`) is ignored, so a mirror written
/// by a newer server never throws on an older build.

enum CareType { watering, fertilizing }

CareType? _careTypeFrom(Object? raw) => switch (raw) {
  'watering' => CareType.watering,
  'fertilizing' => CareType.fertilizing,
  _ => null,
};

/// Parses an ISO string, a date-only string (UTC midnight) or a Firestore
/// [Timestamp] into a UTC [DateTime]; null when absent or unparseable.
DateTime? parseMirrorTime(Object? raw) {
  if (raw is Timestamp) return raw.toDate().toUtc();
  if (raw is DateTime) return raw.toUtc();
  if (raw is String && raw.isNotEmpty) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    // A string with no offset parses as local time; the mirror means UTC.
    if (!parsed.isUtc && !RegExp(r'(Z|[+-]\d\d:?\d\d)$').hasMatch(raw)) {
      return DateTime.utc(
        parsed.year,
        parsed.month,
        parsed.day,
        parsed.hour,
        parsed.minute,
        parsed.second,
        parsed.millisecond,
        parsed.microsecond,
      );
    }
    return parsed.toUtc();
  }
  return null;
}

Map<String, dynamic>? _map(Object? raw) =>
    raw is Map ? Map<String, dynamic>.from(raw) : null;

List<Map<String, dynamic>> _maps(Object? raw) => raw is List
    ? [
        for (final e in raw)
          if (e is Map) Map<String, dynamic>.from(e),
      ]
    : const [];

String _str(Object? raw) => raw is String ? raw : '';

int? _int(Object? raw) => raw is num ? raw.toInt() : null;

class PlantHealth {
  const PlantHealth({
    required this.status,
    required this.label,
    required this.source,
    required this.summary,
    this.updatedAt,
  });

  final String status;
  final String label;
  final String source;
  final String summary;
  final DateTime? updatedAt;

  factory PlantHealth.fromMirror(Map<String, dynamic>? json) {
    final j = json ?? const <String, dynamic>{};
    final status = _str(j['status']);
    return PlantHealth(
      status: status.isEmpty ? 'healthy' : status,
      label: _str(j['label']),
      source: _str(j['source']).isEmpty ? 'default' : _str(j['source']),
      summary: _str(j['summary']),
      updatedAt: parseMirrorTime(j['updated_at']),
    );
  }

  PlantHealth copyWith({
    String? status,
    String? label,
    String? source,
    String? summary,
    DateTime? updatedAt,
  }) => PlantHealth(
    status: status ?? this.status,
    label: label ?? this.label,
    source: source ?? this.source,
    summary: summary ?? this.summary,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

class NextTask {
  const NextTask({
    required this.type,
    required this.due,
    this.awaitingServer = false,
  });

  final CareType type;
  final DateTime due;

  /// True while the phone shows a task it has changed locally and the server
  /// has not yet confirmed (set by the overlay, never by the mirror).
  final bool awaitingServer;

  NextTask copyWith({CareType? type, DateTime? due, bool? awaitingServer}) =>
      NextTask(
        type: type ?? this.type,
        due: due ?? this.due,
        awaitingServer: awaitingServer ?? this.awaitingServer,
      );
}

class CareSettings {
  const CareSettings({
    this.wateringDays,
    this.fertilizingDays,
    this.remindersEnabled = true,
    this.editedByOwner = false,
    this.suggestedWatering,
    this.suggestedFertilizing,
  });

  final int? wateringDays;
  final int? fertilizingDays;
  final bool remindersEnabled;
  final bool editedByOwner;
  final int? suggestedWatering;
  final int? suggestedFertilizing;

  factory CareSettings.fromMirror(Map<String, dynamic>? json) {
    final j = json ?? const <String, dynamic>{};
    final suggested = _map(j['suggested']);
    return CareSettings(
      wateringDays: _int(j['watering_days']),
      fertilizingDays: _int(j['fertilizing_days']),
      // Server model default is True; only an explicit false turns it off.
      remindersEnabled: j['reminders_enabled'] != false,
      editedByOwner: j['edited_by_owner'] == true,
      suggestedWatering: _int(suggested?['watering_days']),
      suggestedFertilizing: _int(suggested?['fertilizing_days']),
    );
  }

  /// Fields passed as null keep their value; to clear a nullable one build a
  /// new [CareSettings] instead.
  CareSettings copyWith({
    int? wateringDays,
    int? fertilizingDays,
    bool? remindersEnabled,
    bool? editedByOwner,
    int? suggestedWatering,
    int? suggestedFertilizing,
  }) => CareSettings(
    wateringDays: wateringDays ?? this.wateringDays,
    fertilizingDays: fertilizingDays ?? this.fertilizingDays,
    remindersEnabled: remindersEnabled ?? this.remindersEnabled,
    editedByOwner: editedByOwner ?? this.editedByOwner,
    suggestedWatering: suggestedWatering ?? this.suggestedWatering,
    suggestedFertilizing: suggestedFertilizing ?? this.suggestedFertilizing,
  );
}

class Conditions {
  const Conditions({
    required this.light,
    this.tempMinC,
    this.tempMaxC,
    this.humidityMin,
    this.humidityMax,
  });

  final String light;
  final int? tempMinC;
  final int? tempMaxC;
  final int? humidityMin;
  final int? humidityMax;

  factory Conditions.fromMirror(Map<String, dynamic> j) => Conditions(
    light: _str(j['light']),
    tempMinC: _int(j['temp_min_c']),
    tempMaxC: _int(j['temp_max_c']),
    humidityMin: _int(j['humidity_min']),
    humidityMax: _int(j['humidity_max']),
  );
}

class CareEntry {
  const CareEntry({
    required this.uuid,
    required this.activity,
    required this.notes,
    this.at,
    this.pending = false,
  });

  final String uuid;
  final String activity;
  final String notes;
  final DateTime? at;

  /// Laid over the mirror from a not-yet-applied outbox action.
  final bool pending;

  factory CareEntry.fromMirror(Map<String, dynamic> j) => CareEntry(
    uuid: _str(j['uuid']),
    activity: _str(j['activity_type']),
    notes: _str(j['notes']),
    at: parseMirrorTime(j['log_date']),
  );
}

class HealthEntry {
  const HealthEntry({
    this.scanUuid,
    this.at,
    required this.status,
    required this.summary,
    required this.source,
  });

  final String? scanUuid;
  final DateTime? at;
  final String status;
  final String summary;
  final String source;

  factory HealthEntry.fromMirror(Map<String, dynamic> j) => HealthEntry(
    scanUuid: j['scan_uuid'] is String ? j['scan_uuid'] as String : null,
    at: parseMirrorTime(j['finished_at']),
    status: _str(j['status']),
    summary: _str(j['summary']),
    source: _str(j['source']),
  );
}

class PendingRescan {
  const PendingRescan({required this.scanUuid, this.createdAt});

  final String scanUuid;
  final DateTime? createdAt;

  factory PendingRescan.fromMirror(Map<String, dynamic> j) => PendingRescan(
    scanUuid: _str(j['scan_uuid']),
    createdAt: parseMirrorTime(j['created_at']),
  );
}

class MyPlant {
  const MyPlant({
    required this.uuid,
    required this.commonName,
    required this.scientificName,
    this.photoUrl,
    required this.health,
    this.nextTasks = const [],
    required this.addedAt,
    this.notes = '',
    this.care = const CareSettings(),
    this.conditions,
    this.recentCare = const [],
    this.healthHistory = const [],
    this.pendingRescans = const [],
    this.mirroredAt,
  });

  final String uuid;
  final String commonName;
  final String scientificName;
  final String? photoUrl;
  final PlantHealth health;
  final List<NextTask> nextTasks;
  final DateTime addedAt;
  final String notes;
  final CareSettings care;
  final Conditions? conditions;
  final List<CareEntry> recentCare;
  final List<HealthEntry> healthHistory;
  final List<PendingRescan> pendingRescans;

  /// When the server last rebuilt this mirror doc (server clock). A change
  /// tells the phone its applied actions are now in the mirror.
  final DateTime? mirroredAt;

  factory MyPlant.fromMirror(Map<String, dynamic> j) {
    final tasks = <NextTask>[];
    for (final t in _maps(j['next_tasks'])) {
      final type = _careTypeFrom(t['task_type']);
      final due = parseMirrorTime(t['scheduled_date']);
      if (type == null || due == null) continue;
      tasks.add(NextTask(type: type, due: due));
    }
    final conditions = _map(j['conditions']);
    return MyPlant(
      uuid: _str(j['uuid']),
      commonName: _str(j['common_name']),
      scientificName: _str(j['scientific_name']),
      photoUrl:
          j['photo_url'] is String && (j['photo_url'] as String).isNotEmpty
          ? j['photo_url'] as String
          : null,
      health: PlantHealth.fromMirror(_map(j['health'])),
      nextTasks: tasks,
      addedAt:
          parseMirrorTime(j['added_at']) ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      notes: _str(j['notes']),
      care: CareSettings.fromMirror(_map(j['care'])),
      conditions: conditions == null ? null : Conditions.fromMirror(conditions),
      recentCare: _maps(j['recent_care']).map(CareEntry.fromMirror).toList(),
      healthHistory: _maps(
        j['health_history'],
      ).map(HealthEntry.fromMirror).toList(),
      pendingRescans: _maps(
        j['pending_rescans'],
      ).map(PendingRescan.fromMirror).toList(),
      mirroredAt: parseMirrorTime(j['mirrored_at']),
    );
  }

  /// Fields passed as null keep their value ([photoUrl] and [conditions]
  /// cannot be cleared this way).
  MyPlant copyWith({
    String? commonName,
    String? scientificName,
    String? photoUrl,
    PlantHealth? health,
    List<NextTask>? nextTasks,
    String? notes,
    CareSettings? care,
    Conditions? conditions,
    List<CareEntry>? recentCare,
    List<HealthEntry>? healthHistory,
    List<PendingRescan>? pendingRescans,
  }) => MyPlant(
    uuid: uuid,
    commonName: commonName ?? this.commonName,
    scientificName: scientificName ?? this.scientificName,
    photoUrl: photoUrl ?? this.photoUrl,
    health: health ?? this.health,
    nextTasks: nextTasks ?? this.nextTasks,
    addedAt: addedAt,
    notes: notes ?? this.notes,
    care: care ?? this.care,
    conditions: conditions ?? this.conditions,
    recentCare: recentCare ?? this.recentCare,
    healthHistory: healthHistory ?? this.healthHistory,
    pendingRescans: pendingRescans ?? this.pendingRescans,
    mirroredAt: mirroredAt,
  );
}
