import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/my_plants/data/my_plants_repository.dart';

void main() {
  test('watchPlants_from_fake_firestore_orders_newest_first', () async {
    final db = FakeFirebaseFirestore();
    final col = db.collection('users').doc('u1').collection('my_plants');
    await col.doc('old').set({
      'uuid': 'old',
      'common_name': 'Old',
      'added_at': '2026-01-01T00:00:00Z',
    });
    await col.doc('new').set({
      'uuid': 'new',
      'common_name': 'New',
      'added_at': '2026-06-01T00:00:00Z',
    });
    await col.doc('none').set({'uuid': 'none', 'common_name': 'NoDate'});
    final snap = await MyPlantsRepository(db).watchPlants('u1').first;
    expect(snap.plants.map((p) => p.uuid).toList(), ['new', 'old', 'none']);
    expect(snap.fromCache, isFalse);
  });

  test('watchPlants_uses_doc_id_when_uuid_missing', () async {
    final db = FakeFirebaseFirestore();
    await db
        .collection('users')
        .doc('u1')
        .collection('my_plants')
        .doc('doc-uuid')
        .set({'common_name': 'NoUuid'});
    final snap = await MyPlantsRepository(db).watchPlants('u1').first;
    expect(snap.plants.single.uuid, 'doc-uuid');
  });

  test('watchActionsSnapshot_reports_from_cache', () async {
    final db = FakeFirebaseFirestore();
    final snap = await MyPlantsRepository(db).watchActionsSnapshot('u1').first;
    expect(snap.actions, isEmpty);
    expect(snap.fromCache, isFalse);
  });

  test('watchPlants is scoped to the uid', () async {
    final db = FakeFirebaseFirestore();
    await db
        .collection('users')
        .doc('other')
        .collection('my_plants')
        .doc('x')
        .set({'uuid': 'x'});
    final snap = await MyPlantsRepository(db).watchPlants('u1').first;
    expect(snap.plants, isEmpty);
  });

  test('watchActions_reports_status_and_reason', () async {
    final db = FakeFirebaseFirestore();
    final col = db
        .collection('users')
        .doc('u1')
        .collection('my_plants_actions');
    await col.doc('a1').set({
      'type': 'water',
      'payload': {'plant_uuid': 'p1'},
      'client_ts': Timestamp.fromDate(DateTime.utc(2026, 12, 18, 10)),
      'status': 'rejected',
      'reason': 'plant_removed',
    });
    await col.doc('a2').set({
      'type': 'note',
      'payload': {'text': 'hi'},
      'client_ts': Timestamp.fromDate(DateTime.utc(2026, 12, 18, 11)),
    });
    final actions = await MyPlantsRepository(db).watchActions('u1').first;
    final a1 = actions.firstWhere((a) => a.id == 'a1');
    expect(a1.type, 'water');
    expect(a1.payload['plant_uuid'], 'p1');
    expect(a1.clientTs, DateTime.utc(2026, 12, 18, 10));
    expect(a1.status, 'rejected');
    expect(a1.reason, 'plant_removed');
    expect(a1.pendingWrite, isFalse);
    final a2 = actions.firstWhere((a) => a.id == 'a2');
    expect(a2.status, isNull);
    expect(a2.reason, isNull);
  });
}
