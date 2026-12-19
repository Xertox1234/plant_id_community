import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/api_service.dart';
import '../../services/auth_service.dart';
import '../../services/firestore_service.dart';
import 'data/my_plants_outbox.dart';
import 'data/my_plants_repository.dart';
import 'data/pending_overlay.dart';
import 'models/my_plant.dart';

export 'data/my_plants_outbox.dart' show MyPlantsOutbox, RejectionNotice;
export 'data/pending_overlay.dart' show DueItem, dayOffset, pendingKeptScans;

/// The overlaid plants, whether the mirror came from the cache only, and
/// whether any action is still waiting for the server.
typedef MyPlantsView = (List<MyPlant>, {bool fromCache, bool hasPending});

final myPlantsRepositoryProvider = Provider<MyPlantsRepository>(
  (ref) => MyPlantsRepository(ref.watch(firebaseFirestoreProvider)),
);

/// The server's mirror; empty while signed out.
final myPlantsMirrorProvider = StreamProvider<MirrorSnapshot>((ref) {
  final uid = ref.watch(currentUserIdProvider);
  if (uid == null) {
    return Stream.value(const MirrorSnapshot(plants: [], fromCache: false));
  }
  return ref.watch(myPlantsRepositoryProvider).watchPlants(uid);
});

/// The outbox, processed actions included; empty while signed out.
final myPlantsActionsProvider = StreamProvider<ActionsSnapshot>((ref) {
  final uid = ref.watch(currentUserIdProvider);
  if (uid == null) {
    return Stream.value(const ActionsSnapshot(actions: [], fromCache: false));
  }
  return ref.watch(myPlantsRepositoryProvider).watchActionsSnapshot(uid);
});

final myPlantsOutboxProvider = Provider<MyPlantsOutbox>(
  (ref) => MyPlantsOutbox(
    db: ref.watch(firebaseFirestoreProvider),
    api: ref.watch(apiServiceProvider),
    uid: ref.watch(currentUserIdProvider),
  ),
);

/// Flushes on app resume and whenever the outbox snapshot stops being
/// cache-only (the reconnect signal, and the first server answer at start).
/// The write-side trigger lives in [MyPlantsOutbox] itself. Kept alive by
/// [myPlantsProvider], so it runs whenever a screen shows My Plants.
final myPlantsFlushTriggersProvider = Provider<void>((ref) {
  final outbox = ref.watch(myPlantsOutboxProvider);
  final lifecycle = AppLifecycleListener(
    onResume: () => unawaited(outbox.flush()),
  );
  ref.onDispose(lifecycle.dispose);
  ref.listen<AsyncValue<ActionsSnapshot>>(myPlantsActionsProvider, (
    previous,
    next,
  ) {
    final wasCacheOnly = previous?.value?.fromCache ?? true;
    final now = next.value;
    if (now != null && !now.fromCache && wasCacheOnly) {
      unawaited(outbox.flush());
    }
  });
});

/// The device clock; injectable for tests.
final myPlantsClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

/// Actions the server has applied (their docs are gone) that the mirror does
/// not show yet; see [AppliedActionHolder]. Re-checked on every outbox and
/// mirror snapshot, and when the oldest hold runs out.
class HeldActionsNotifier extends Notifier<List<ActionDoc>> {
  final _holder = AppliedActionHolder();
  String? _uid;
  Timer? _expiry;

  @override
  List<ActionDoc> build() {
    final uid = ref.watch(currentUserIdProvider);
    if (uid != _uid) {
      _holder.clear();
      _uid = uid;
    }
    final now = ref.watch(myPlantsClockProvider)();
    final mirror = ref.watch(myPlantsMirrorProvider).value;
    final actions = ref.watch(myPlantsActionsProvider).value;
    if (actions != null) {
      _holder.onActions(actions, mirror?.plants ?? const [], now);
    }
    if (mirror != null) _holder.release(mirror, now);
    final next = _holder.nextExpiry;
    if (next != null) {
      _expiry = Timer(
        next.difference(now) + const Duration(milliseconds: 1),
        ref.invalidateSelf,
      );
      ref.onDispose(() => _expiry?.cancel());
    }
    return _holder.held;
  }
}

final heldActionsProvider =
    NotifierProvider<HeldActionsNotifier, List<ActionDoc>>(
      HeldActionsNotifier.new,
    );

final myPlantsProvider = Provider<AsyncValue<MyPlantsView>>((ref) {
  ref.watch(myPlantsFlushTriggersProvider);
  final held = ref.watch(heldActionsProvider);
  final mirror = ref.watch(myPlantsMirrorProvider);
  final actions = ref.watch(myPlantsActionsProvider);
  // Reloading = the stream was rebuilt (an account switch): its value is the
  // last account's. A snapshot of the same stream never reloads.
  if (mirror.isLoading) return const AsyncLoading();
  final m = mirror.value;
  if (m == null) {
    return AsyncError(mirror.error!, mirror.stackTrace ?? StackTrace.empty);
  }
  // Wait for the outbox too (same reload rule), so a pending change never
  // flickers in after the mirror. An unreadable outbox shows the bare mirror.
  if (actions.isLoading) return const AsyncLoading();
  final list = actions.value?.actions ?? const <ActionDoc>[];
  return AsyncData((
    // Applied-but-not-yet-mirrored first: they were made before the rest.
    applyPending(applyPending(m.plants, held), list),
    fromCache: m.fromCache,
    hasPending: list.any((a) => a.status == null),
  ));
});

final myPlantProvider = Provider.family<MyPlant?, String>((ref, uuid) {
  final plants = ref.watch(myPlantsProvider).value?.$1 ?? const <MyPlant>[];
  return plants.where((p) => p.uuid == uuid).firstOrNull;
});

/// The device clock's "now", re-read at the next local midnight and on every
/// app resume, so a due list never says "Today" for yesterday.
final myPlantsTodayProvider = Provider<DateTime>((ref) {
  final now = ref.watch(myPlantsClockProvider)();
  final midnight = DateTime(now.year, now.month, now.day + 1);
  final timer = Timer(
    midnight.difference(now) + const Duration(seconds: 1),
    ref.invalidateSelf,
  );
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(() {
    timer.cancel();
    lifecycle.dispose();
  });
  return now;
});

/// Care due today or earlier on the overlaid plants, most late first.
final dueCareProvider = Provider<List<DueItem>>((ref) {
  final plants = ref.watch(myPlantsProvider).value?.$1 ?? const <MyPlant>[];
  return dueCareFor(plants, ref.watch(myPlantsTodayProvider));
});

/// [dueCareProvider] plus the tasks just logged on this phone and not yet
/// confirmed ([NextTask.awaitingServer]), so the list's "Needs care today"
/// can show them as done instead of dropping them at the tap.
final needsCareTodayProvider = Provider<List<DueItem>>((ref) {
  final plants = ref.watch(myPlantsProvider).value?.$1 ?? const <MyPlant>[];
  return dueCareFor(
    plants,
    ref.watch(myPlantsTodayProvider),
    includeAwaiting: true,
  );
});

/// Scans kept on this phone that the server has not applied yet.
final pendingKeptScansProvider = Provider<Set<String>>(
  (ref) => pendingKeptScans([
    ...ref.watch(heldActionsProvider),
    ...?ref.watch(myPlantsActionsProvider).value?.actions,
  ]),
);

/// Injectable so tests can use an in-memory store.
final seenRejectionsStoreProvider = Provider<SeenRejectionsStore>(
  (ref) => const SecureSeenRejectionsStore(),
);

/// The rejected action ids already shown, oldest first (persisted).
class SeenRejectionsNotifier extends AsyncNotifier<List<String>> {
  @override
  Future<List<String>> build() => ref.watch(seenRejectionsStoreProvider).load();

  /// Marks [actionId] shown, for good. Call it when its SnackBar is shown.
  Future<void> ack(String actionId) async {
    final current = state.value ?? await future;
    final next = withSeenRejection(current, actionId);
    if (identical(next, current)) return;
    state = AsyncData(next);
    await ref.read(seenRejectionsStoreProvider).save(next);
  }
}

final seenRejectionsProvider =
    AsyncNotifierProvider<SeenRejectionsNotifier, List<String>>(
      SeenRejectionsNotifier.new,
    );

/// Rejected actions not shown yet, oldest first. A notice stays here until
/// [SeenRejectionsNotifier.ack] (the list screen acks each as it shows its
/// SnackBar), so one that arrives while no screen is open is shown later,
/// never lost; the server keeps a rejected doc for 7 days.
final rejectionNoticesProvider = Provider<List<RejectionNotice>>((ref) {
  if (ref.watch(currentUserIdProvider) == null) return const [];
  final seen = ref.watch(seenRejectionsProvider).value;
  if (seen == null) return const [];
  final actions = ref.watch(myPlantsActionsProvider).value?.actions;
  if (actions == null) return const [];
  return unseenRejections(actions, seen.toSet());
});
