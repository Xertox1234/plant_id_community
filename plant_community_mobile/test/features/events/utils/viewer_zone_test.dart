import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_timezone');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<String?> read() {
    final container = ProviderContainer.test();
    container.listen(viewerZoneProvider, (_, _) {});
    return container.read(viewerZoneProvider.future);
  }

  test("is the phone's zone", () async {
    messenger.setMockMethodCallHandler(channel, (_) async => 'America/Denver');
    expect(await read(), 'America/Denver');
  });

  test('is null when the phone cannot say', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'no'),
    );
    expect(await read(), isNull);
  });
}
