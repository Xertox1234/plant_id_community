import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../services/firestore_service.dart';
import '../models/my_plant.dart';

part 'my_plants_mirror.g.dart';

/// One emission of the server's My Plants mirror for a user.
@immutable
class MirrorSnapshot {
  const MirrorSnapshot({
    required this.plants,
    this.isFromCache = false,
    this.hasPendingWrites = false,
  });

  /// Every parsable mirror doc, in no particular order.
  final List<MyPlant> plants;

  /// True when this emission came from the local cache (offline, or the
  /// server answer is still on its way).
  final bool isFromCache;
  final bool hasPendingWrites;
}

/// `users/{uid}/my_plants`, the read-only mirror the server rebuilds after
/// every change. Metadata changes are included so [MirrorSnapshot.isFromCache]
/// flips to false when the server answers, even with an unchanged list.
@riverpod
Stream<MirrorSnapshot> myPlantsMirror(Ref ref, String uid) {
  // Reading the service applies the offline persistence settings before the
  // first query.
  ref.watch(firestoreServiceProvider);
  final firestore = ref.watch(firebaseFirestoreProvider);
  return firestore
      .collection('users')
      .doc(uid)
      .collection('my_plants')
      .snapshots(includeMetadataChanges: true)
      .map(
        (snapshot) => MirrorSnapshot(
          plants: [
            for (final doc in snapshot.docs) ?_parse(doc.id, doc.data()),
          ],
          isFromCache: snapshot.metadata.isFromCache,
          hasPendingWrites: snapshot.metadata.hasPendingWrites,
        ),
      );
}

MyPlant? _parse(String id, Map<String, dynamic> data) {
  try {
    return MyPlant.fromMirror(id, data);
  } catch (e) {
    if (kDebugMode) {
      debugPrint('[MY_PLANTS] Skipping unreadable mirror doc $id: $e');
    }
    return null;
  }
}
