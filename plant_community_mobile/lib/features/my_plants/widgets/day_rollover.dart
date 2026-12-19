import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/my_plants_view.dart';

/// Rebuilds My Plants' day buckets ("Today", "1 day late") just after each
/// local midnight and whenever the app comes back to the foreground: they
/// are calendar days, so they go stale without any data changing.
///
/// For every My Plants screen that shows due care; call
/// [startDayRollover] from `initState`.
mixin DayRollover<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  Timer? _midnight;
  AppLifecycleListener? _lifecycle;
  late DateTime Function() _rolloverClock;

  /// [now] is the screen's clock (injected by tests).
  void startDayRollover(DateTime Function() now) {
    _rolloverClock = now;
    _lifecycle = AppLifecycleListener(onResume: _refreshDays);
    _scheduleMidnight();
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  void _refreshDays() {
    if (!mounted) return;
    ref.invalidate(myPlantsViewProvider);
  }

  /// Fires just after the next local midnight, then schedules the next one.
  void _scheduleMidnight() {
    _midnight?.cancel();
    final now = _rolloverClock().toLocal();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(next.difference(now) + const Duration(seconds: 1), () {
      if (!mounted) return;
      _refreshDays();
      _scheduleMidnight();
    });
  }
}
