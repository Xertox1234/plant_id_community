import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Injectable Firestore instance.
///
/// Production uses the real `FirebaseFirestore.instance`; tests override this
/// with a `FakeFirebaseFirestore` so the real repository logic (queries,
/// parsing, ordering, error handling) runs against an in-memory backend instead
/// of being re-implemented by a hand-rolled mock. Mirrors the plain-`Provider`
/// injection convention used by `apiServiceProvider` (see
/// docs/patterns/riverpod.md).
///
/// Offline persistence with an unlimited cache is set here, on first read
/// (the identified-plants service that used to set it is gone). Guarded: the
/// settings can no longer change once the instance has been used.
final firebaseFirestoreProvider = Provider<FirebaseFirestore>((ref) {
  final db = FirebaseFirestore.instance;
  try {
    db.settings = const Settings(
      persistenceEnabled: true,
      cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
    );
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[FIRESTORE] Persistence settings not applied: $e');
    }
  }
  return db;
});

/// Drops this device's Firestore offline cache (`users/<uid>/...` documents
/// persisted for offline use): [FirebaseFirestore.terminate], then
/// [FirebaseFirestore.clearPersistence], which the SDK only allows on an
/// instance that is terminated or not yet started.
///
/// The app keeps using Firestore afterwards in the same process. The Dart
/// [FirebaseFirestore] object stays cached, but `terminate` removes the
/// native instance from the plugin's cache (iOS
/// `destroyCachedInstanceForFirestore`, Android
/// `destroyCachedFirebaseFirestoreInstanceForKey`), and the next call
/// (`clearPersistence` here, then the next sign-in's queries) builds a fresh
/// native instance with the same settings (cloud_firestore 6.10.2).
Future<void> clearFirestoreOfflineCache(FirebaseFirestore firestore) async {
  await firestore.terminate();
  await firestore.clearPersistence();
}

/// Seam for [clearFirestoreOfflineCache] on the app's Firestore, so a widget
/// test can fake it. Resolved lazily: reading the real instance throws when
/// Firebase is not initialised, and the caller treats that as non-fatal.
final firestoreOfflineCacheClearerProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => clearFirestoreOfflineCache(ref.read(firebaseFirestoreProvider)),
);

/// Seam for [FirebaseFirestore.waitForPendingWrites] on the app's Firestore:
/// resolves once the signed-in user's queued writes are acknowledged by the
/// backend. Only meaningful while that user is still signed in, because the
/// queue is per user (todo 704 review). Throws when Firebase is not
/// initialised, which the caller treats as "not flushed".
final firestorePendingWritesFlusherProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => ref.read(firebaseFirestoreProvider).waitForPendingWrites(),
);
