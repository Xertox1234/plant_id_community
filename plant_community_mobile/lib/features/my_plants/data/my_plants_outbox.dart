import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

import '../../../services/api_service.dart';
import '../models/my_plant.dart';
import 'my_plants_repository.dart';

/// The phone's only way to change My Plants: each change is one doc in
/// `users/{uid}/my_plants_actions` (shape fixed by `validAction` in
/// `firebase/firestore.rules`), which the server applies and then mirrors.
///
/// A write is never awaited to the server: offline, Firestore keeps it in
/// its cache (the overlay shows it at once) and sends it on reconnect. Once
/// the server has the doc, [flush] asks the API to apply it now rather than
/// at the next beat sweep.
class MyPlantsOutbox {
  MyPlantsOutbox({
    required FirebaseFirestore db,
    required ApiService api,
    required String? uid,
  }) : _db = db,
       _api = api,
       _uid = uid;

  /// Relative to the API base URL, which already ends in `/api/v1`. The
  /// garden_calendar router is mounted under `calendar/api/`; the backend's
  /// `test_flush_route_matches_phone_constant` pins the same string.
  static const flushPath = '/calendar/api/my-plants/actions/flush/';

  final FirebaseFirestore _db;
  final ApiService _api;
  final String? _uid;
  bool _flushing = false;
  bool _again = false;

  Future<void> logCare(String plant, CareType activity) =>
      _write('log_care', {'plant': plant, 'activity': activity.name});

  Future<void> setSchedule(
    String plant, {
    int? wateringDays,
    int? fertilizingDays,
    bool? remindersEnabled,
  }) => _write('set_schedule', {
    'plant': plant,
    'watering_days': ?wateringDays,
    'fertilizing_days': ?fertilizingDays,
    'reminders_enabled': ?remindersEnabled,
  });

  Future<void> setHealth(String plant, String status) =>
      _write('set_health', {'plant': plant, 'status': status});

  Future<void> edit(String plant, {String? commonName, String? notes}) =>
      _write('edit', {
        'plant': plant,
        'common_name': ?commonName,
        'notes': ?notes,
      });

  Future<void> remove(String plant) => _write('remove', {'plant': plant});

  Future<void> keepScan(String scan) => _write('keep_scan', {'scan': scan});

  /// Throws [StateError] at once when signed out; otherwise completes as
  /// soon as the write is queued locally.
  Future<void> _write(String type, Map<String, Object> payload) {
    final uid = _uid;
    if (uid == null) throw StateError('Sign in to change My Plants.');
    final written = _db
        .collection('users')
        .doc(uid)
        .collection('my_plants_actions')
        .doc(const Uuid().v4())
        .set({
          'type': type,
          'payload': payload,
          // The device clock, on purpose: it orders this phone's actions.
          'client_ts': Timestamp.fromDate(DateTime.now()),
        });
    unawaited(
      written.then(
        (_) => flush(),
        onError: (Object e) =>
            debugPrint('[MY_PLANTS] action write failed: ${e.runtimeType}'),
      ),
    );
    return Future.value();
  }

  /// Asks the server to apply the queued actions now. Never concurrent: a
  /// call while one is in flight returns at once and makes it run exactly
  /// once more when it ends, so a doc written meanwhile is not left for the
  /// beat sweep. Never throws.
  Future<void> flush() async {
    if (_uid == null) return;
    if (_flushing) {
      _again = true;
      return;
    }
    _flushing = true;
    try {
      do {
        _again = false;
        try {
          await _api.post(flushPath);
        } catch (e) {
          _logFlushFailure(e);
        }
      } while (_again);
    } finally {
      _flushing = false;
    }
  }
}

/// 503 (Firebase down), 429 and offline are expected: the beat sweep catches
/// up, so they stay silent. Any other 4xx means the flush itself is broken
/// (wrong path, auth), so it is logged with its status code only: no body,
/// no ids. Anything else logs its type.
void _logFlushFailure(Object e) {
  final int? code = switch (e) {
    ApiException(:final statusCode) => statusCode,
    DioException(:final response) => response?.statusCode,
    _ => null,
  };
  if (e is ApiException || e is DioException) {
    if (code == null || code == 503 || code == 429) return;
    if (code >= 400 && code < 500) {
      debugPrint('[MY_PLANTS] flush refused: HTTP $code');
      return;
    }
  }
  debugPrint('[MY_PLANTS] flush failed: ${e.runtimeType}');
}

/// A queued action the server refused, shown to the user once.
class RejectionNotice {
  const RejectionNotice({
    required this.actionId,
    required this.type,
    required this.reason,
  });

  final String actionId;
  final String type;
  final String reason;

  String get message => switch (reason) {
    'plant_gone' => 'That plant was already removed.',
    'not_undecided' => 'That scan was already decided on another device.',
    'scan_not_found' => 'That scan is no longer available.',
    _ => "A change couldn't be saved. Try again.",
  };
}

/// The rejected action ids already shown, oldest first.
abstract class SeenRejectionsStore {
  Future<List<String>> load();

  Future<void> save(List<String> ids);
}

/// [SeenRejectionsStore] in flutter_secure_storage (the app's device store;
/// it has no SharedPreferences). Total: a failure reads as "none seen".
class SecureSeenRejectionsStore implements SeenRejectionsStore {
  const SecureSeenRejectionsStore([
    this._storage = const FlutterSecureStorage(),
  ]);

  static const key = 'my_plants_seen_rejections';

  final FlutterSecureStorage _storage;

  @override
  Future<List<String>> load() async {
    try {
      final raw = await _storage.read(key: key);
      if (raw == null) return [];
      final data = jsonDecode(raw);
      return data is List
          ? [for (final id in data) ?(id is String ? id : null)]
          : [];
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> save(List<String> ids) async {
    try {
      await _storage.write(key: key, value: jsonEncode(ids));
    } catch (_) {
      // Unavailable: a notice may show again after a restart.
    }
  }
}

/// How many seen rejection ids are kept (the newest).
const seenRejectionsKeep = 200;

/// The rejected actions in [actions] not yet in [seen], in outbox order:
/// each waits here until a screen has shown it and acked it.
List<RejectionNotice> unseenRejections(
  List<ActionDoc> actions,
  Set<String> seen,
) => [
  for (final a in actions)
    if (a.status == 'rejected' && !seen.contains(a.id))
      RejectionNotice(actionId: a.id, type: a.type, reason: a.reason ?? ''),
];

/// [stored] with [id] appended (once), trimmed to the newest
/// [seenRejectionsKeep].
List<String> withSeenRejection(List<String> stored, String id) {
  if (stored.contains(id)) return stored;
  final next = [...stored, id];
  return next.length > seenRejectionsKeep
      ? next.sublist(next.length - seenRejectionsKeep)
      : next;
}
