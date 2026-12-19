import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/routing/app_router.dart';
import '../../profile/forum_notification_settings_card.dart'
    show apiErrorMessage;
import '../../scan/capture_steps.dart';
import '../../scan/scan_card_actions.dart';
import '../../scan/scan_decisions.dart';
import '../../scan/scan_job_api.dart';
import '../../scan/scan_job_tracker.dart';
import '../../scan/widgets/short_scan_card.dart';
import '../providers.dart';
import '../rescan_label.dart';

// "New scans — keep or dismiss" on My Plants (mockup frame 1): the scans
// still waiting for a decision, moved here from the old collection screen
// with their minute clock. The screen hides the ones whose keep is queued
// on this phone (`pendingKeptScansProvider`).

/// Undecided scans still inside their decide-by time, newest first. One
/// past it goes at once, without waiting for the server's sweep; one with
/// no decide-by (the server always sets it) is left out.
List<ScanJob> liveUndecidedCards(List<ScanJob> jobs, DateTime at) {
  final live = [
    for (final j in jobs)
      if (j.decideBy != null && j.decideBy!.isAfter(at)) j,
  ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return live;
}

/// Builds the live undecided cards ([liveUndecidedCards] of [jobs] at [now]) and
/// rebuilds every minute while at least one is live, so the countdowns tick
/// and an expired card drops out. With no live card the timer is off, so an
/// empty My Plants never rebuilds on its own.
class UndecidedMinuteClock extends StatefulWidget {
  const UndecidedMinuteClock({
    super.key,
    required this.now,
    required this.jobs,
    required this.builder,
  });

  final DateTime Function() now;
  final List<ScanJob> jobs;
  final Widget Function(BuildContext context, List<ScanJob> cards) builder;

  @override
  State<UndecidedMinuteClock> createState() => _UndecidedMinuteClockState();
}

class _UndecidedMinuteClockState extends State<UndecidedMinuteClock> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(UndecidedMinuteClock old) {
    super.didUpdateWidget(old);
    _syncTimer();
  }

  /// Runs the timer only while a card is live.
  void _syncTimer() {
    final live = liveUndecidedCards(widget.jobs, widget.now()).isNotEmpty;
    if (live && _timer == null) {
      _timer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (!mounted) return;
        setState(() {});
        _syncTimer();
      });
    } else if (!live) {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, liveUndecidedCards(widget.jobs, widget.now()));
}

/// One undecided scan in My Plants: View opens the full result, Dismiss
/// erases it, and a half-result the tracker can still re-run offers Try
/// again (the same rule as `/scans/<id>`).
class UndecidedScanCard extends ConsumerWidget {
  const UndecidedScanCard({super.key, required this.job, required this.now});

  final ScanJob job;
  final DateTime Function() now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canRetry = watchCanRetryScan(ref, job.id);
    // Only a re-scan reads the plants, so a new-plant card never waits on
    // (or rebuilds with) the mirror.
    final rescanLabel = job.plantUuid == null
        ? null
        : rescanLabelFor(
            job,
            ref.watch(myPlantsProvider).value?.$1 ?? const [],
          );
    return ShortScanCard(
      job: job,
      now: now,
      rescanLabel: rescanLabel,
      onView: () => context.push(scanFullResultPath(job.id)),
      onDismiss: () => _dismiss(context, ref),
      onTryAgain: canRetry ? () => _tryAgain(context, ref) : null,
    );
  }

  void _tryAgain(BuildContext context, WidgetRef ref) {
    final mode = ref.read(scanJobTrackerProvider).lastCapture?.mode;
    final messenger = ScaffoldMessenger.maybeOf(context);
    unawaited(
      reportScanRetry(
        ref.read(scanJobTrackerProvider.notifier).retry(),
        mode: mode ?? ScanMode.diagnose,
        messenger: messenger,
      ),
    );
  }

  Future<void> _dismiss(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await ref.read(scanDecisionsProvider).dismiss(job.id);
    } catch (e) {
      debugPrint('[SCAN_JOB] Dismiss from My Plants failed: ${e.runtimeType}');
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            apiErrorMessage(e) ?? "Couldn't dismiss the scan. Try again.",
          ),
        ),
      );
      return;
    }
    clearTrackedScanPill(container, job.id);
  }
}
