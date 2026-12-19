import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';

import '../../../services/api_service.dart';
import '../../../services/auth_service.dart';
import '../../../services/firestore_service.dart';
import '../my_plants_constants.dart';
import 'my_plants_mirror.dart';
import 'pending_actions.dart';

part 'my_plants_outbox.g.dart';

/// Writes one outbox doc: `users/{uid}/my_plants_actions/{id}`. Completes
/// when the server acknowledges the write (never while offline), and fails
/// when the Firestore rules refuse it. A seam so tests can hold the ack.
typedef ActionDocWriter =
    Future<void> Function(String uid, String id, Map<String, Object> data);

final myPlantsActionWriterProvider = Provider<ActionDocWriter>((ref) {
  final firestore = ref.watch(firebaseFirestoreProvider);
  return (uid, id, data) => firestore
      .collection('users')
      .doc(uid)
      .collection('my_plants_actions')
      .doc(id)
      .set(data);
});

class _Held {
  _Held(this.uid, this.action, this.clientTs, this.timer);

  final String uid;
  final PlantAction action;
  final DateTime clientTs;
  final Timer timer;
}

/// Queues the owner's changes to the Firestore outbox, which the server
/// applies, and asks the server to apply them now ([flush]).
///
/// A write is never awaited by the UI: offline it completes only when the
/// server acks it, which may be days later after a restart (Firestore's
/// persisted queue keeps it). [flush] is chained on that ack, so the server
/// is never asked before the doc has landed.
class MyPlantsOutbox {
  MyPlantsOutbox(this._ref);

  final Ref _ref;
  final Map<String, _Held> _held = {};
  Timer? _flushTimer;
  Completer<void>? _window;
  Future<void>? _inFlight;
  bool _again = false;
  bool _disposed = false;

  MyPlantsPending get _pending => _ref.read(myPlantsPendingProvider.notifier);
  DateTime _now() => _ref.read(myPlantsClockProvider)();

  /// Queues [a] and returns its action id. With a zero [undoWindow] it is
  /// written now; otherwise it is held in memory (and shown) until the
  /// window ends, the app goes to the background, or [undo].
  String send(PlantAction a, {Duration undoWindow = Duration.zero}) {
    final uid = _ref.read(currentUserIdProvider);
    if (uid == null) throw StateError('My Plants needs a signed-in user');
    final id = const Uuid().v4();
    final clientTs = _now();
    if (undoWindow <= Duration.zero) {
      _write(uid, id, a, clientTs);
    } else {
      _held[id] = _Held(uid, a, clientTs, Timer(undoWindow, () => _commit(id)));
      _pending.hold(id, a, clientTs);
    }
    return id;
  }

  /// Drops [actionId] if it is still in its undo window; true when it was.
  bool undo(String actionId) {
    final held = _held.remove(actionId);
    if (held == null) return false;
    held.timer.cancel();
    _pending.release(actionId);
    return true;
  }

  /// Call once a [RejectionNotice] has been shown, so it leaves
  /// `MyPlantsView.rejections`. (It is never produced again either way.)
  void dismissRejection(String actionId) => _pending.dismissRejection(actionId);

  /// Writes every held action now (the app is going to the background).
  Future<void> commitHeld() async {
    for (final id in List.of(_held.keys)) {
      _commit(id);
    }
  }

  void _commit(String id) {
    final held = _held.remove(id);
    if (held == null || _disposed) return;
    held.timer.cancel();
    _write(held.uid, id, held.action, held.clientTs);
  }

  void _write(String uid, String id, PlantAction a, DateTime clientTs) {
    _pending.writing(id, a, clientTs);
    final data = <String, Object>{
      'type': a.type,
      'payload': a.payload(),
      'client_ts': Timestamp.fromDate(clientTs),
    };
    unawaited(
      _ref
          .read(myPlantsActionWriterProvider)(uid, id, data)
          .then(
            (_) {
              if (_disposed) return;
              _pending.acked(id);
              unawaited(flush());
            },
            onError: (Object e) {
              debugPrint('[MY_PLANTS] Action $id (${a.type}) not saved: $e');
              if (!_disposed) _pending.failed(id, a.type);
            },
          ),
    );
  }

  /// Asks the server to apply the outbox now. Calls within
  /// [myPlantsFlushCoalesce] share one POST, and only one POST runs at a
  /// time: a call during one makes one more after it. Never throws: offline
  /// (or a 503) the server's sweep applies the actions later.
  Future<void> flush() {
    if (_disposed) return Future<void>.value();
    final inFlight = _inFlight;
    if (inFlight != null) {
      _again = true;
      return inFlight;
    }
    final window = _window;
    if (window != null) return window.future;
    final next = Completer<void>();
    _window = next;
    _flushTimer = Timer(myPlantsFlushCoalesce, () {
      _window = null;
      _flushTimer = null;
      final post = _post();
      _inFlight = post;
      post.whenComplete(() {
        _inFlight = null;
        next.complete();
        if (_again && !_disposed) {
          _again = false;
          unawaited(flush());
        }
      });
    });
    return next.future;
  }

  Future<void> _post() async {
    try {
      await _ref.read(apiServiceProvider).post(myPlantsFlushPath);
    } on ApiException catch (e) {
      if (!e.connectivity && e.statusCode != 503) {
        debugPrint('[MY_PLANTS] Flush failed: $e');
      }
    } catch (e) {
      debugPrint('[MY_PLANTS] Flush failed: $e');
    }
  }

  void _dispose(ActionDocWriter writer) {
    _disposed = true;
    _flushTimer?.cancel();
    final window = _window;
    if (window != null && !window.isCompleted) window.complete();
    // The signed-in user changed: write what was held for the old one, best
    // effort, so a tap in its undo window is not lost.
    for (final entry in _held.entries) {
      final h = entry.value;
      h.timer.cancel();
      unawaited(
        writer(h.uid, entry.key, {
          'type': h.action.type,
          'payload': h.action.payload(),
          'client_ts': Timestamp.fromDate(h.clientTs),
        }).catchError((Object e) {
          debugPrint('[MY_PLANTS] Held action ${entry.key} not saved: $e');
        }),
      );
    }
    _held.clear();
  }
}

/// The signed-in user's outbox. Commits held actions when the app goes to
/// the background, flushes when it comes back and when the mirror changes
/// from cached to live (the phone is back online).
@Riverpod(keepAlive: true)
MyPlantsOutbox myPlantsOutbox(Ref ref) {
  final uid = ref.watch(currentUserIdProvider);
  final outbox = MyPlantsOutbox(ref);
  final writer = ref.read(myPlantsActionWriterProvider);
  // Held actions are written at the first sign of leaving: iOS may suspend
  // the app right after `inactive`/`hidden`, before `paused` ever arrives.
  // commitHeld is idempotent (a second call finds nothing held).
  final lifecycle = AppLifecycleListener(
    onInactive: () => unawaited(outbox.commitHeld()),
    onHide: () => unawaited(outbox.commitHeld()),
    onPause: () => unawaited(outbox.commitHeld()),
    onResume: () => unawaited(outbox.flush()),
  );
  ref.onDispose(() {
    lifecycle.dispose();
    outbox._dispose(writer);
  });
  if (uid != null) {
    ref.listen(myPlantsMirrorProvider(uid), (previous, next) {
      final wasCached = previous?.value?.isFromCache;
      if (wasCached == true && next.value?.isFromCache == false) {
        unawaited(outbox.flush());
      }
    });
  }
  return outbox;
}
