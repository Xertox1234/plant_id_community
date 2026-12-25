/// The phone's time zone, for events. Nothing else in events asks for it.
library;

import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'viewer_zone.g.dart';

/// An IANA zone name, or null when the phone cannot say.
@riverpod
Future<String?> viewerZone(Ref ref) async {
  try {
    return (await FlutterTimezone.getLocalTimezone()).identifier;
  } catch (_) {
    // No plugin (a test, an unsupported platform) or a platform error.
    return null;
  }
}
