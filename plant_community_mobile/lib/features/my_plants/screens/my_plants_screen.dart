import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/routing/main_shell.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../services/auth_service.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../profile/forum_notification_settings_card.dart'
    show apiErrorMessage;
import '../../scan/capture_steps.dart';
import '../../scan/scan_card_actions.dart';
import '../../scan/scan_decisions.dart';
import '../../scan/scan_job_api.dart';
import '../../scan/scan_job_tracker.dart';
import '../../scan/widgets/short_scan_card.dart';
import '../data/my_plants_outbox.dart';
import '../data/my_plants_view.dart';
import '../data/pending_actions.dart';
import '../models/my_plant.dart';
import '../my_plants_constants.dart';
import '../widgets/due_row.dart';
import '../widgets/plant_tile.dart';
import '../widgets/sync_badge.dart';

/// The My Plants tab (mockup screen 1): the title, a search field, "Needs
/// care today" with one-tap Watered / Fed, the plant grid, and the scans
/// still waiting for keep or dismiss.
///
/// It reads the server's Firestore mirror through [myPlantsViewProvider],
/// with the owner's pending changes laid over it, so it works offline.
/// "Today" and "late" are calendar days, so the view is rebuilt at the next
/// local midnight and whenever the app comes back to the foreground.
class MyPlantsScreen extends ConsumerStatefulWidget {
  const MyPlantsScreen({super.key, this.now});

  /// The clock for due labels, countdowns and the midnight refresh;
  /// defaults to [myPlantsClockProvider]. Injected by tests.
  final DateTime Function()? now;

  @override
  ConsumerState<MyPlantsScreen> createState() => _MyPlantsScreenState();
}

class _MyPlantsScreenState extends ConsumerState<MyPlantsScreen> {
  final _search = TextEditingController();
  String _query = '';
  Timer? _midnight;
  late final AppLifecycleListener _lifecycle;
  final _shownRejections = <String>{};

  DateTime _now() {
    final DateTime Function() clock =
        widget.now ?? ref.read(myPlantsClockProvider);
    return clock();
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refreshDays);
    _scheduleMidnight();
    ref.listenManual(
      myPlantsViewProvider.select((v) => v.rejections),
      (_, next) => _showRejections(next),
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _lifecycle.dispose();
    _search.dispose();
    super.dispose();
  }

  /// Rebuilds the day buckets ("Today", "1 day late") from the clock.
  void _refreshDays() {
    if (!mounted) return;
    ref.invalidate(myPlantsViewProvider);
  }

  /// Fires just after the next local midnight, then schedules the next one.
  void _scheduleMidnight() {
    _midnight?.cancel();
    final now = _now().toLocal();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(next.difference(now) + const Duration(seconds: 1), () {
      if (!mounted) return;
      _refreshDays();
      _scheduleMidnight();
    });
  }

  /// Shows each new rejection once as a SnackBar, then dismisses it.
  void _showRejections(List<RejectionNotice> notices) {
    final fresh = [
      for (final n in notices)
        if (_shownRejections.add(n.actionId)) n,
    ];
    if (fresh.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      final outbox = ref.read(myPlantsOutboxProvider);
      for (final n in fresh) {
        messenger?.showSnackBar(SnackBar(content: Text(n.message)));
        outbox.dismissRejection(n.actionId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final uid = ref.watch(currentUserIdProvider);
    final Widget body;
    if (uid == null || uid.isEmpty) {
      body = _WithTitle(
        child: _Message(
          icon: LucideIcons.user,
          title: 'Sign in to see your plants',
          body:
              'Your plants sync across devices and stay available offline '
              'once you sign in.',
          action: ClayButton(
            label: 'Sign in',
            icon: LucideIcons.logIn,
            onPressed: () => context.push(AppRoutes.login),
          ),
        ),
      );
    } else {
      final view = ref.watch(myPlantsViewProvider);
      final error = view.error;
      if (!view.loaded && error != null) {
        // firestore.rules refuse a sign-in whose email is not verified
        // (todo 707), so "check your connection" would be the wrong advice.
        body = _WithTitle(
          child: error is FirebaseException && error.code == 'permission-denied'
              ? const _Message(
                  icon: LucideIcons.mailCheck,
                  title: 'Verify your email to see your plants',
                  body: 'Open the link we emailed you, then finish signing in.',
                )
              : const _Message(
                  icon: LucideIcons.cloudOff,
                  title: "Couldn't load your plants",
                  body: 'Check your connection and try again.',
                ),
        );
      } else if (!view.loaded) {
        body = const _WithTitle(
          child: Center(child: CircularProgressIndicator()),
        );
      } else {
        body = _body(context, view, ext);
      }
    }
    return Scaffold(body: SafeArea(bottom: false, child: body));
  }

  Widget _body(
    BuildContext context,
    MyPlantsView view,
    GreenThumbExtension ext,
  ) {
    final undecidedAsync = ref.watch(undecidedScansProvider);
    // A fetch error (offline) hides the section; the grid still shows.
    final undecided = undecidedAsync.hasError
        ? const <ScanJob>[]
        : undecidedAsync.value ?? const <ScanJob>[];
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty
        ? view.plants
        : [
            for (final p in view.plants)
              if (p.commonName.toLowerCase().contains(q) ||
                  p.scientificName.toLowerCase().contains(q))
                p,
          ];
    final pad = ext.padScreen;

    return _MinuteClock(
      now: _now,
      jobs: undecided,
      builder: (context, cards) {
        final empty = view.plants.isEmpty && cards.isEmpty;
        return RefreshIndicator.adaptive(
          onRefresh: _refresh,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: _LargeTitle(
                  trailing: SyncBadge(
                    offline: view.isFromCache,
                    syncing: view.syncing,
                  ),
                ),
              ),
              if (empty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: MainShell.fabClearanceOf(context),
                    child: const _EmptyState(),
                  ),
                )
              else ...[
                if (view.plants.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, AppSpacing.xs, pad, 0),
                    sliver: SliverToBoxAdapter(
                      child: _SearchField(
                        controller: _search,
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    ),
                  ),
                if (view.dueToday.isNotEmpty) ...[
                  _header(
                    'Needs care today',
                    trailing: _SeeAll(
                      onTap: () => context.push(AppRoutes.careList),
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: pad),
                    sliver: SliverToBoxAdapter(
                      child: _DueSection(
                        due: view.dueToday,
                        now: _now,
                        onDone: _logCare,
                      ),
                    ),
                  ),
                ],
                if (view.plants.isNotEmpty) ...[
                  _header(
                    'Your plants',
                    trailing: Text(
                      '${shown.length}',
                      style: AppTypography.bodySm.copyWith(
                        color: ext.ink3,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: pad),
                    sliver: _PlantGrid(
                      plants: shown,
                      now: _now,
                      showScanTile: q.isEmpty,
                      emptyText: 'No plants match “${_query.trim()}”',
                    ),
                  ),
                ],
                if (cards.isNotEmpty) ...[
                  _header(
                    'New scans',
                    trailing: Text(
                      'keep or dismiss',
                      style: AppTypography.bodySm.copyWith(color: ext.ink3),
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: pad),
                    sliver: SliverList.separated(
                      itemCount: cards.length,
                      separatorBuilder: (_, _) => SizedBox(height: ext.gapY),
                      itemBuilder: (context, i) {
                        final job = cards[i];
                        final ref0 = job.plant;
                        final plant = ref0 == null
                            ? null
                            : view.plantById(ref0.uuid);
                        final plantName = plant?.commonName.trim();
                        return _UndecidedCard(
                          key: ValueKey(job.id),
                          job: job,
                          now: _now,
                          title: ref0 == null
                              ? null
                              : 'Re-scan of ${plantName == null || plantName.isEmpty ? job.result?.plantName ?? 'a plant' : plantName}',
                        );
                      },
                    ),
                  ),
                ],
                // The FAB clearance belongs on the LAST sliver, so the
                // last row scrolls clear of the floating button.
                SliverPadding(
                  padding:
                      EdgeInsets.only(bottom: pad + AppSpacing.md) +
                      MainShell.fabClearanceOf(context),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  SliverPadding _header(String title, {Widget? trailing}) => SliverPadding(
    padding: EdgeInsets.fromLTRB(
      context.canopy.padScreen,
      AppSpacing.lg,
      context.canopy.padScreen,
      AppSpacing.sm + 2,
    ),
    sliver: SliverToBoxAdapter(
      child: _SectionHeader(title: title, trailing: trailing),
    ),
  );

  /// Pull to refresh: refetches the undecided list (a scan finished on
  /// another device) and asks the server to apply queued changes now.
  Future<void> _refresh() async {
    ref.invalidate(undecidedScansProvider);
    final flush = ref.read(myPlantsOutboxProvider).flush();
    try {
      await ref.read(undecidedScansProvider.future);
    } catch (e) {
      debugPrint('[MY_PLANTS] Undecided refresh failed: ${e.runtimeType}');
    }
    unawaited(flush);
  }

  /// "Watered" / "Fed": queued with an undo window, shown at once.
  void _logCare(DueCare due) {
    final outbox = ref.read(myPlantsOutboxProvider);
    final id = outbox.send(
      LogCare(plant: due.plant.uuid, activity: due.task.taskType),
      undoWindow: myPlantsUndoWindow,
    );
    unawaited(HapticFeedback.lightImpact());
    final verb = due.task.taskType == 'watering' ? 'Watered' : 'Fed';
    final name = due.plant.commonName.trim().isEmpty
        ? due.plant.scientificName
        : due.plant.commonName;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('$verb $name'),
          duration: myPlantsUndoWindow,
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => outbox.undo(id),
          ),
        ),
      );
  }
}

/// "My Plants", large and left-aligned, with the sync badge at the end.
class _LargeTitle extends StatelessWidget {
  const _LargeTitle({this.trailing});

  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        ext.padScreen,
        AppSpacing.md,
        ext.padScreen,
        AppSpacing.sm + 2,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                'My Plants',
                style: AppTypography.display.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A state with no list (signed out, loading, error): the title, then
/// [child] filling the rest.
class _WithTitle extends StatelessWidget {
  const _WithTitle({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const _LargeTitle(),
      Expanded(child: child),
    ],
  );
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Expanded(
        child: Semantics(
          header: true,
          child: Text(
            title,
            style: AppTypography.h3.copyWith(
              fontSize: 18,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ),
      if (trailing != null) ...[
        const SizedBox(width: AppSpacing.sm),
        Flexible(child: trailing!),
      ],
    ],
  );
}

class _SeeAll extends StatelessWidget {
  const _SeeAll({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      textStyle: AppTypography.bodySm.copyWith(fontWeight: FontWeight.w500),
    ),
    child: const Text('See all', semanticsLabel: 'See all care'),
  );
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppSpacing.rTileMd),
      borderSide: BorderSide(color: ext.line),
    );
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
      style: AppTypography.body.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
      ),
      decoration: InputDecoration(
        hintText: 'Search your plants',
        hintStyle: AppTypography.body.copyWith(color: ext.ink3),
        prefixIcon: Icon(LucideIcons.search, size: 18, color: ext.ink3),
        suffixIcon: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => controller.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  tooltip: 'Clear search',
                  icon: Icon(LucideIcons.x, size: 18, color: ext.ink2),
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
        ),
        filled: true,
        fillColor: ext.surface2,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(
            color: Theme.of(context).colorScheme.primary,
            width: 1.5,
          ),
        ),
      ),
    );
  }
}

/// The dark summary card and one [DueRow] per due task. A logged row leaves
/// by closing its space rather than jumping.
class _DueSection extends StatelessWidget {
  const _DueSection({
    required this.due,
    required this.now,
    required this.onDone,
  });

  final List<DueCare> due;
  final DateTime Function() now;
  final void Function(DueCare) onDone;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSize(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DueSummary(
            due: due,
            now: now,
            onTap: () => context.push(AppRoutes.careList),
          ),
          for (final d in due) ...[
            const SizedBox(height: AppSpacing.sm),
            DueRow(
              key: ValueKey('${d.plant.uuid}/${d.task.taskType}'),
              plant: d.plant,
              task: d.task,
              now: now,
              onDone: () => onDone(d),
            ),
          ],
        ],
      ),
    );
  }
}

/// "Water 2 plants" with the names (and how late a late one is), plus a
/// "Fertilize · …" line when feeding is due too. Opens the Care list.
class _DueSummary extends StatelessWidget {
  const _DueSummary({
    required this.due,
    required this.now,
    required this.onTap,
  });

  final List<DueCare> due;
  final DateTime Function() now;
  final VoidCallback onTap;

  static String _plants(int n) => n == 1 ? '1 plant' : '$n plants';

  String _names(List<DueCare> list, {bool withLate = false}) {
    final at = now();
    return [
      for (final d in list)
        withLate && daysUntil(d.task.scheduledDate, at) < 0
            ? '${_name(d)} (${dueLabel(d.task.scheduledDate, at)})'
            : _name(d),
    ].join(' · ');
  }

  static String _name(DueCare d) => d.plant.commonName.trim().isEmpty
      ? d.plant.scientificName
      : d.plant.commonName;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final water = [
      for (final d in due)
        if (d.task.taskType == 'watering') d,
    ];
    final feed = [
      for (final d in due)
        if (d.task.taskType == 'fertilizing') d,
    ];
    final lead = water.isNotEmpty ? water : feed;
    final title = water.isNotEmpty
        ? 'Water ${_plants(water.length)}'
        : 'Fertilize ${_plants(feed.length)}';
    final subtitle = _names(lead, withLate: true);
    final feedLine = water.isNotEmpty && feed.isNotEmpty
        ? 'Fertilize · ${_names(feed)}'
        : null;
    final fg = cs.onPrimary;
    final radius = BorderRadius.circular(AppSpacing.rLg - 2);

    return Semantics(
      button: true,
      label: [title, subtitle, ?feedLine, 'Open care list'].join('. '),
      excludeSemantics: true,
      child: Material(
        color: cs.primary,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          splashColor: fg.withValues(alpha: 0.10),
          highlightColor: fg.withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppSpacing.rSm + 2),
                  ),
                  child: Icon(
                    water.isNotEmpty ? LucideIcons.droplet : LucideIcons.sprout,
                    size: 18,
                    color: fg,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AppTypography.body.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: fg,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodySm.copyWith(
                          color: fg.withValues(alpha: 0.82),
                        ),
                      ),
                      if (feedLine != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          feedLine,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodySm.copyWith(
                            color: fg.withValues(alpha: 0.82),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Icon(LucideIcons.chevronRight, size: 18, color: fg),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The plants two to a row, then the "Scan a new plant" tile. Rows, not a
/// fixed-extent grid, so a tile grows with long names and large text and
/// both tiles of a row share its height.
class _PlantGrid extends StatelessWidget {
  const _PlantGrid({
    required this.plants,
    required this.now,
    required this.showScanTile,
    required this.emptyText,
  });

  final List<MyPlant> plants;
  final DateTime Function() now;
  final bool showScanTile;
  final String emptyText;

  static const _gap = 12.0;

  @override
  Widget build(BuildContext context) {
    if (plants.isEmpty && !showScanTile) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
          child: Text(
            emptyText,
            textAlign: TextAlign.center,
            style: AppTypography.body.copyWith(color: context.canopy.ink2),
          ),
        ),
      );
    }
    final tiles = <Widget>[
      for (final p in plants)
        PlantTile(
          key: ValueKey(p.uuid),
          plant: p,
          now: now,
          morphKey: PlantTile.morphKeyFor(p.uuid),
          photoKey: PlantTile.photoKeyFor(p.uuid),
          onOpen: () => context.push(myPlantPath(p.uuid)),
        ),
      if (showScanTile)
        ScanNewPlantTile(onTap: () => context.push(AppRoutes.camera)),
    ];
    final rows = (tiles.length + 1) ~/ 2;
    return SliverList.separated(
      itemCount: rows,
      separatorBuilder: (_, _) => const SizedBox(height: _gap),
      itemBuilder: (context, r) {
        final left = tiles[r * 2];
        final right = r * 2 + 1 < tiles.length ? tiles[r * 2 + 1] : null;
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: left),
              const SizedBox(width: _gap),
              Expanded(child: right ?? const SizedBox.shrink()),
            ],
          ),
        );
      },
    );
  }
}

/// Undecided scans still inside their decide-by time, newest first. One
/// past it goes at once, without waiting for the server's sweep; one with
/// no decide-by (the server always sets it) is left out.
List<ScanJob> _liveCards(List<ScanJob> jobs, DateTime at) {
  final live = [
    for (final j in jobs)
      if (j.decideBy != null && j.decideBy!.isAfter(at)) j,
  ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  return live;
}

/// Builds the live undecided cards ([_liveCards] of [jobs] at [now]) and
/// rebuilds every minute while at least one is live, so the countdowns tick
/// and an expired card drops out. With no live card the timer is off.
class _MinuteClock extends StatefulWidget {
  const _MinuteClock({
    required this.now,
    required this.jobs,
    required this.builder,
  });

  final DateTime Function() now;
  final List<ScanJob> jobs;
  final Widget Function(BuildContext context, List<ScanJob> cards) builder;

  @override
  State<_MinuteClock> createState() => _MinuteClockState();
}

class _MinuteClockState extends State<_MinuteClock> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(_MinuteClock old) {
    super.didUpdateWidget(old);
    _syncTimer();
  }

  void _syncTimer() {
    final live = _liveCards(widget.jobs, widget.now()).isNotEmpty;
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
      widget.builder(context, _liveCards(widget.jobs, widget.now()));
}

/// One undecided scan: View opens the full result, Dismiss erases it, and a
/// half-result the tracker can still re-run offers Try again.
class _UndecidedCard extends ConsumerWidget {
  const _UndecidedCard({
    super.key,
    required this.job,
    required this.now,
    this.title,
  });

  final ScanJob job;
  final DateTime Function() now;
  final String? title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canRetry = watchCanRetryScan(ref, job.id);
    return ShortScanCard(
      job: job,
      now: now,
      title: title,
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

/// A message with no list under it: a mark, a heading, one or two lines,
/// and an optional action, a little above centre.
class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.title,
    required this.body,
    this.action,
  });

  final IconData icon;
  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    return Align(
      alignment: const Alignment(0, -0.5),
      child: SingleChildScrollView(
        padding: EdgeInsets.all(ext.padScreen),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 300),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  color: ext.surface2,
                  shape: BoxShape.circle,
                  border: Border.all(color: ext.line),
                ),
                child: Icon(icon, size: 40, color: ext.leaf),
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                title,
                textAlign: TextAlign.center,
                style: AppTypography.h2.copyWith(color: cs.onSurface),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                body,
                textAlign: TextAlign.center,
                style: AppTypography.body.copyWith(color: ext.ink2),
              ),
              if (action != null) ...[
                const SizedBox(height: AppSpacing.lg),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) => _Message(
    icon: LucideIcons.sprout,
    title: 'No plants yet',
    body:
        'Take a photo of a plant to learn its name.\nThe ones you keep live here.',
    action: ClayButton(
      label: 'Identify a plant',
      icon: LucideIcons.camera,
      onPressed: () => context.push(AppRoutes.camera),
    ),
  );
}
