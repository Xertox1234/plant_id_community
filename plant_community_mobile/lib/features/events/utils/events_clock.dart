/// What time it is, for the events screens. Tests replace it.
library;

import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'events_clock.g.dart';

@riverpod
DateTime Function() eventsClock(Ref ref) => DateTime.now;
