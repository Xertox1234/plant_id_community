/// What the event page hands to the phone. Tests replace both.
library;

import 'dart:ui' show Rect;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens the phone's share sheet for a link. An iPad shows it as a bubble, and
/// needs the button it comes from.
final eventShareProvider = Provider<Future<void> Function(Uri, Rect? origin)>(
  (ref) => (uri, origin) async {
    await SharePlus.instance.share(
      ShareParams(uri: uri, sharePositionOrigin: origin),
    );
  },
);

/// Opens a link outside the app, and says whether it opened.
final eventBrowserProvider = Provider<Future<bool> Function(Uri)>(
  (ref) =>
      (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
);
