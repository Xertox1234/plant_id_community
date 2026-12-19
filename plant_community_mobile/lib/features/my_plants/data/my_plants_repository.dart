import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/my_plant.dart';

/// The mirror read as the phone sees it. [fromCache] is true while the data
/// came from the local cache only (offline or not yet confirmed by the server).
class MirrorSnapshot {
  const MirrorSnapshot({required this.plants, required this.fromCache});

  final List<MyPlant> plants;
  final bool fromCache;
}

/// One outbox document in `users/{uid}/my_plants_actions`. [status] and
/// [reason] are written by the server once it has applied or rejected it;
/// [pendingWrite] is true until Firestore has accepted the write.
class ActionDoc {
  const ActionDoc({
    required this.id,
    required this.type,
    required this.payload,
    this.clientTs,
    this.status,
    this.reason,
    required this.pendingWrite,
  });

  final String id;
  final String type;
  final Map<String, dynamic> payload;
  final DateTime? clientTs;
  final String? status;
  final String? reason;
  final bool pendingWrite;

  factory ActionDoc.fromSnapshot(
    QueryDocumentSnapshot<Map<String, dynamic>> d,
  ) {
    final data = d.data();
    final payload = data['payload'];
    return ActionDoc(
      id: d.id,
      type: data['type'] is String ? data['type'] as String : '',
      payload: payload is Map ? Map<String, dynamic>.from(payload) : const {},
      clientTs: parseMirrorTime(data['client_ts']),
      status: data['status'] is String ? data['status'] as String : null,
      reason: data['reason'] is String ? data['reason'] as String : null,
      pendingWrite: d.metadata.hasPendingWrites,
    );
  }
}

class MyPlantsRepository {
  MyPlantsRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> _col(String uid, String name) =>
      _db.collection('users').doc(uid).collection(name);

  /// The user's mirrored plants, newest added first (sorted on the client so
  /// no Firestore index is needed and a doc missing `added_at` still lists).
  Stream<MirrorSnapshot> watchPlants(String uid) {
    return _col(uid, 'my_plants').snapshots(includeMetadataChanges: true).map((
      snap,
    ) {
      final plants = snap.docs.map(_plantFrom).toList()
        ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
      return MirrorSnapshot(
        plants: plants,
        fromCache: snap.metadata.isFromCache,
      );
    });
  }

  /// The doc id IS the plant uuid; it stands in when the data lacks one.
  static MyPlant _plantFrom(QueryDocumentSnapshot<Map<String, dynamic>> d) {
    final data = d.data();
    final uuid = data['uuid'];
    return MyPlant.fromMirror(
      uuid is String && uuid.isNotEmpty ? data : {...data, 'uuid': d.id},
    );
  }

  Stream<List<ActionDoc>> watchActions(String uid) =>
      watchActionsSnapshot(uid).map((s) => s.actions);

  /// The outbox with its cache state: a snapshot that is no longer
  /// [ActionsSnapshot.fromCache] is the phone's "back online" signal.
  Stream<ActionsSnapshot> watchActionsSnapshot(String uid) {
    return _col(uid, 'my_plants_actions')
        .snapshots(includeMetadataChanges: true)
        .map(
          (snap) => ActionsSnapshot(
            actions: snap.docs.map(ActionDoc.fromSnapshot).toList(),
            fromCache: snap.metadata.isFromCache,
          ),
        );
  }
}

class ActionsSnapshot {
  const ActionsSnapshot({required this.actions, required this.fromCache});

  final List<ActionDoc> actions;
  final bool fromCache;
}
