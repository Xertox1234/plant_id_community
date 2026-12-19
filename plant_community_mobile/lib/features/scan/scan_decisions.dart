import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../shared/widgets/api_image.dart';
import '../my_plants/data/my_plants_outbox.dart';
import '../my_plants/data/pending_actions.dart';
import 'scan_job_api.dart';

/// One scan job, fetched fresh by id (the tracker's copy is gone after a
/// restart or a push tap). No automatic retry: a failure shows the error
/// screen at once rather than spinning through Riverpod's backoff.
final scanJobProvider = FutureProvider.autoDispose.family<ScanJob, String>(
  (ref, id) => ref.watch(scanJobApiProvider).get(id),
  retry: (_, _) => null,
);

/// Finished scans the user has not kept or dismissed yet (My Plants shows
/// them as cards). Empty while signed out.
final undecidedScansProvider = FutureProvider.autoDispose<List<ScanJob>>((
  ref,
) async {
  if (ref.watch(currentUserIdProvider) == null) return const [];
  return ref.watch(scanJobApiProvider).undecided();
});

/// Keep and dismiss through the scan API. An [ApiException] from the server
/// step propagates for the UI to show, except an offline keep, which is
/// queued instead.
class ScanDecisions {
  ScanDecisions(this._ref);

  final Ref _ref;

  String _requireUid() {
    final uid = _ref.read(currentUserIdProvider);
    if (uid == null) throw StateError('Sign in to keep or remove a scan.');
    return uid;
  }

  /// Keeps [job]. The server marks it kept and adds it to My Plants (a new
  /// plant, or the plant a re-scan belongs to); the mirror then shows it.
  /// Nothing is written to `identified_plants` any more.
  ///
  /// Offline ([ApiException.connectivity]) the keep is queued as a
  /// `keep_scan` outbox action, which the server applies when the phone is
  /// back, and this returns normally.
  Future<void> keep(ScanJob job) async {
    if (job.result == null) {
      throw StateError('Cannot keep a scan that has no result.');
    }
    _requireUid();
    try {
      await _refreshIfRefused(
        job.id,
        () => _ref.read(scanJobApiProvider).keep(job.id),
      );
    } on ApiException catch (e) {
      if (!e.connectivity) rethrow;
      _ref.read(myPlantsOutboxProvider).send(KeepScan(scan: job.id));
    }
    _ref.invalidate(undecidedScansProvider);
  }

  Future<void> dismiss(String jobId) async {
    await _refreshIfRefused(
      jobId,
      () => _ref.read(scanJobApiProvider).dismiss(jobId),
    );
    _ref.invalidate(undecidedScansProvider);
    await _evictPhotos(jobId);
  }

  /// Runs the server step of a decision. A refusal (404: the scan is gone;
  /// 409: another device decided first) also reloads the undecided list and
  /// the job, so the screen re-renders from the server's answer; the error
  /// still propagates for the SnackBar.
  Future<void> _refreshIfRefused(
    String jobId,
    Future<void> Function() call,
  ) async {
    try {
      await call();
    } on ApiException catch (e) {
      if (e.statusCode == 404 || e.statusCode == 409) {
        _ref.invalidate(undecidedScansProvider);
        _ref.invalidate(scanJobProvider(jobId));
      }
      rethrow;
    }
  }

  /// Drops the erased scan's photos from the phone's photo caches. Never
  /// fails the decision: the server step already succeeded.
  Future<void> _evictPhotos(String jobId) async {
    try {
      await evictScanPhotos(_ref.read(privatePhotoCacheProvider), jobId);
    } catch (e) {
      debugPrint('[SCAN_JOB] Photo eviction failed: ${e.runtimeType}');
    }
  }
}

final scanDecisionsProvider = Provider<ScanDecisions>(ScanDecisions.new);
