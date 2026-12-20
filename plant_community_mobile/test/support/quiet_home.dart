import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:plant_community_mobile/features/home/home_providers.dart';

/// For a test that mounts the Home tab without caring what it shows: the
/// blog post and forum thread it would otherwise fetch resolve to nothing.
/// Unfaked, those requests fail and Riverpod reschedules them, which ends
/// the test with a pending timer (docs/rules/flutter.md: every provider a
/// mounted screen reads must succeed).
List<Override> get quietHomeOverrides => [
  homeLatestPostProvider.overrideWith((ref) async => null),
  homeThreadProvider.overrideWith((ref) async => null),
];
