import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';

void main() {
  const uuid = '3f1c2a4e-1111-4222-8333-444455556666';

  test('the camera route passes a UUID ?plant= through', () {
    expect(cameraPlantParam(uuid), uuid);
    expect(cameraPlantParam(uuid.toUpperCase()), uuid);
    expect(cameraRescanPath(uuid), '/camera?plant=$uuid');
  });

  test('anything else is ignored', () {
    expect(cameraPlantParam(null), isNull);
    expect(cameraPlantParam(''), isNull);
    expect(cameraPlantParam('plant-1'), isNull);
    expect(cameraPlantParam('$uuid/../x'), isNull);
    expect(cameraPlantParam('$uuid\n'), isNull);
  });
}
