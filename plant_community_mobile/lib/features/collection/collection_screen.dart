import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../../core/constants/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../shared/widgets/api_image.dart';
import '../../shared/widgets/canopy_surfaces.dart';
import '../../shared/widgets/clay_button.dart';
import '../../core/routing/app_router.dart';
import '../../core/theme/green_thumb_extension.dart';
import '../../models/plant.dart';
import '../../services/auth_service.dart';
import '../../services/firestore_service.dart';
import '../profile/forum_notification_settings_card.dart' show apiErrorMessage;
import '../scan/capture_steps.dart';
import '../scan/scan_card_actions.dart';
import '../scan/scan_decisions.dart';
import '../scan/scan_job_api.dart';
import '../scan/scan_job_tracker.dart';
import '../my_plants/providers.dart';
import '../my_plants/rescan_label.dart';
import '../scan/widgets/short_scan_card.dart';
import 'package:plant_community_mobile/core/routing/main_shell.dart';

/// Identified-plant collection hub.
///
/// Reads the user's plant collection from [plantsStreamProvider] — Firestore
/// with offline persistence — so the list is available offline, updates in real
/// time, and syncs across devices. Shows a sync/offline badge driven by the
/// snapshot metadata, and graceful signed-out / loading / error / empty states.
///
/// Finished scans still waiting for a keep-or-dismiss decision come first,
/// as [ShortScanCard]s; a long-press on a kept plant offers Remove.
class CollectionScreen extends ConsumerWidget {
  const CollectionScreen({super.key, this.now});

  /// The clock for the undecided cards' countdown; defaults to
  /// [DateTime.now]. Injected by tests.
  final DateTime Function()? now;

  static const removeActionKey = Key('plant-remove-action');
  static const removeConfirmKey = Key('plant-remove-confirm');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ext =
        Theme.of(context).extension<GreenThumbExtension>() ??
        GreenThumbExtension.fallback;
    final uid = ref.watch(currentUserIdProvider);

    // No toolbar: the large title is the first thing in the page and
    // scrolls away with the plants (owner decision, Cook round 3).
    return Scaffold(
      body: SafeArea(
        // `/collection` is not auth-guarded, so the uid can be null. Branch on
        // it rather than passing an empty string into the provider (which would
        // throw in FirestoreService._validateUserId).
        child: uid == null || uid.isEmpty
            ? _WithTitle(
                ext: ext,
                child: _Message(
                  icon: LucideIcons.user,
                  title: 'Sign in to see your collection',
                  body:
                      'Your identified plants sync across devices and stay '
                      'available offline once you sign in.',
                  ext: ext,
                  action: ClayButton(
                    label: 'Sign in',
                    icon: LucideIcons.logIn,
                    onPressed: () => context.push(AppRoutes.login),
                  ),
                ),
              )
            : ref
                  .watch(plantsStreamProvider(uid))
                  .when(
                    // Riverpod retries a failed stream for about a minute;
                    // without this the screen shows a spinner all that time.
                    skipLoadingOnReload: true,
                    loading: () => _WithTitle(
                      ext: ext,
                      child: const Center(child: CircularProgressIndicator()),
                    ),
                    // firestore.rules refuse a sign-in whose email is not
                    // verified (todo 707), so "check your connection" would
                    // be the wrong advice for that account.
                    error: (error, _) => _WithTitle(
                      ext: ext,
                      child: _isPermissionDenied(error)
                          ? _Message(
                              icon: LucideIcons.mailCheck,
                              title: 'Verify your email to see your collection',
                              body:
                                  'Open the link we emailed you, then finish '
                                  'signing in.',
                              ext: ext,
                            )
                          : _Message(
                              icon: LucideIcons.cloudOff,
                              title: "Couldn't load your collection",
                              body: 'Check your connection and try again.',
                              ext: ext,
                            ),
                    ),
                    data: (snapshot) => _CollectionBody(
                      snapshot: snapshot,
                      ext: ext,
                      now: now ?? DateTime.now,
                    ),
                  ),
      ),
    );
  }
}

/// "My Plants", large and left-aligned at the top of the page.
class _LargeTitle extends StatelessWidget {
  const _LargeTitle({required this.ext});

  final GreenThumbExtension ext;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        ext.padScreen,
        AppSpacing.md,
        ext.padScreen,
        AppSpacing.xs,
      ),
      child: Semantics(
        header: true,
        child: Text(
          'My Plants',
          style: AppTypography.display.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ),
    );
  }
}

/// A state with no list (signed out, loading, error): the title, then
/// [child] filling the rest.
class _WithTitle extends StatelessWidget {
  const _WithTitle({required this.ext, required this.child});

  final GreenThumbExtension ext;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _LargeTitle(ext: ext),
      Expanded(child: child),
    ],
  );
}

bool _isPermissionDenied(Object error) =>
    error is FirebaseException && error.code == 'permission-denied';

/// Renders the populated collection: the undecided scans, the count eyebrow +
/// sync badge, then either the plant grid (with an "add" tile) or an
/// empty-state call to action (only when there are no undecided cards either).
class _CollectionBody extends ConsumerWidget {
  const _CollectionBody({
    required this.snapshot,
    required this.ext,
    required this.now,
  });

  final PlantsSnapshot snapshot;
  final GreenThumbExtension ext;
  final DateTime Function() now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plants = snapshot.plants;
    // A fetch error (offline) hides the section; the kept grid still shows.
    // A refetch (after a dismiss) keeps the previous cards, no flicker.
    final undecidedAsync = ref.watch(undecidedScansProvider);
    final undecided = undecidedAsync.hasError
        ? const <ScanJob>[]
        : undecidedAsync.value ?? const <ScanJob>[];

    return _MinuteClock(
      now: now,
      jobs: undecided,
      builder: (context, cards) => RefreshIndicator.adaptive(
        onRefresh: () => _refreshUndecided(ref),
        child: CustomScrollView(
          // Pull to refresh works even when the content is short.
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(child: _LargeTitle(ext: ext)),
            // The summary: how many plants, when the newest arrived, and the
            // sync state. Quiet on purpose: the app bar already names the
            // screen, and the photos below are the content.
            if (plants.isNotEmpty || cards.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  ext.padScreen,
                  AppSpacing.sm,
                  ext.padScreen,
                  AppSpacing.lg,
                ),
                sliver: SliverToBoxAdapter(
                  child: _Summary(
                    plants: plants,
                    snapshot: snapshot,
                    ext: ext,
                    now: now,
                  ),
                ),
              ),
            if (cards.isNotEmpty) ...[
              _sectionHeader(
                context,
                'New scans',
                count: '${cards.length}',
                hint: 'Keep or dismiss',
              ),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: ext.padScreen),
                sliver: SliverList.separated(
                  itemCount: cards.length,
                  separatorBuilder: (_, _) => SizedBox(height: ext.gapY),
                  itemBuilder: (context, i) => _UndecidedCard(
                    key: ValueKey(cards[i].id),
                    job: cards[i],
                    now: now,
                  ),
                ),
              ),
              if (plants.isNotEmpty)
                _sectionHeader(
                  context,
                  'Kept',
                  count: '${plants.length}',
                  topGap: AppSpacing.lg + AppSpacing.sm,
                ),
            ],
            if (plants.isEmpty && cards.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: MainShell.fabClearanceOf(context),
                  child: _EmptyState(ext: ext),
                ),
              )
            else
              // The FAB clearance belongs on the LAST sliver, so the last
              // row scrolls clear of the floating button.
              SliverPadding(
                padding:
                    EdgeInsets.fromLTRB(
                      ext.padScreen,
                      0,
                      ext.padScreen,
                      ext.padScreen,
                    ) +
                    MainShell.fabClearanceOf(context),
                sliver: SliverLayoutBuilder(
                  builder: (context, constraints) {
                    final gap = AppSpacing.sm + AppSpacing.xs;
                    final cell = (constraints.crossAxisExtent - gap) / 2;
                    return SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 2,
                        mainAxisSpacing: gap,
                        crossAxisSpacing: gap,
                        // The 4:3 photo plus the text block, which grows
                        // with the reader's text size.
                        mainAxisExtent:
                            cell / _PlantCard._photoAspect +
                            _PlantCard.infoHeight(context),
                      ),
                      delegate: SliverChildListDelegate([
                        for (final p in plants)
                          _PlantCard(plant: p, ext: ext, now: now),
                        _AddCard(ext: ext),
                      ]),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// A section title with its count, shown only when the screen has two
  /// sections (new scans waiting for a decision, then the kept plants).
  Widget _sectionHeader(
    BuildContext context,
    String title, {
    String? count,
    String? hint,
    double topGap = 0,
  }) {
    final theme = Theme.of(context);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        ext.padScreen,
        topGap,
        ext.padScreen,
        AppSpacing.sm + AppSpacing.xs,
      ),
      sliver: SliverToBoxAdapter(
        child: Semantics(
          header: true,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              // Title and count share the room; the hint gives way first,
              // so a large text size wraps instead of overflowing.
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: title),
                      if (count != null)
                        TextSpan(
                          text: '  $count',
                          style: AppTypography.uiLabel.copyWith(
                            color: ext.ink2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                    ],
                  ),
                  style: AppTypography.h3.copyWith(
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
              if (hint != null) ...[
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Text(
                    hint,
                    textAlign: TextAlign.end,
                    style: AppTypography.meta.copyWith(color: ext.ink2),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Pull to refresh: refetches the undecided list (a scan finished on
  /// another device, say). A failure only hides the section.
  static Future<void> _refreshUndecided(WidgetRef ref) async {
    ref.invalidate(undecidedScansProvider);
    try {
      await ref.read(undecidedScansProvider.future);
    } catch (e) {
      debugPrint('[COLLECTION] Undecided refresh failed: ${e.runtimeType}');
    }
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
/// and an expired card drops out. With no live card the timer is off, so an
/// empty My Plants never rebuilds on its own.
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

  /// Runs the timer only while a card is live.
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

/// One undecided scan in My Plants: View opens the full result, Dismiss
/// erases it, and a half-result the tracker can still re-run offers Try
/// again (the same rule as `/scans/<id>`).
class _UndecidedCard extends ConsumerWidget {
  const _UndecidedCard({super.key, required this.job, required this.now});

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

/// Small pill that surfaces Firestore sync state. Renders nothing when fully
/// synced from the server; shows "Syncing…" for pending local writes and
/// "Offline" when data is served from the local cache.
class _SyncBadge extends StatelessWidget {
  const _SyncBadge({required this.snapshot, required this.ext});

  final PlantsSnapshot snapshot;
  final GreenThumbExtension ext;

  @override
  Widget build(BuildContext context) {
    final IconData icon;
    final String label;
    if (snapshot.hasPendingWrites) {
      icon = LucideIcons.refreshCw;
      label = 'Syncing…';
    } else if (snapshot.isFromCache) {
      icon = LucideIcons.cloudOff;
      label = 'Offline';
    } else {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: ext.ink3.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppSpacing.rXs),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: ext.ink2),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: ext.ink2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// "4 plants · Last added Dec 3", with the sync badge at the end. The count
/// and the date are the only facts the collection has about itself.
class _Summary extends StatelessWidget {
  const _Summary({
    required this.plants,
    required this.snapshot,
    required this.ext,
    required this.now,
  });

  final List<Plant> plants;
  final PlantsSnapshot snapshot;
  final GreenThumbExtension ext;
  final DateTime Function() now;

  @override
  Widget build(BuildContext context) {
    final count = '${plants.length} ${plants.length == 1 ? "plant" : "plants"}';
    final newest = plants.isEmpty
        ? null
        : plants.map((p) => p.timestamp).reduce((a, b) => a.isAfter(b) ? a : b);
    final style = AppTypography.bodySm.copyWith(
      color: ext.ink2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      children: [
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: count,
                  style: style.copyWith(fontWeight: FontWeight.w600),
                ),
                if (newest != null)
                  TextSpan(
                    text: '  ·  Last added ${_addedLabel(newest, now())}',
                  ),
              ],
            ),
            style: style,
            maxLines: 2,
          ),
        ),
        _SyncBadge(snapshot: snapshot, ext: ext),
      ],
    );
  }
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// "today", "yesterday", "3 days ago", then "Dec 3" ("Dec 3, 2025" in
/// another year). Never the ISO form.
String _addedLabel(DateTime at, DateTime now) {
  final local = at.toLocal();
  final today = DateUtils.dateOnly(now.toLocal());
  final days = today.difference(DateUtils.dateOnly(local)).inDays;
  if (days <= 0) return 'today';
  if (days == 1) return 'yesterday';
  if (days < 7) return '$days days ago';
  final label = '${_months[local.month - 1]} ${local.day}';
  return local.year == today.year ? label : '$label, ${local.year}';
}

/// A kept plant: its photo, its name, and when it was added. Long-press
/// (or the Remove semantics action) offers Remove.
class _PlantCard extends StatelessWidget {
  const _PlantCard({required this.plant, required this.ext, required this.now});

  final Plant plant;
  final GreenThumbExtension ext;
  final DateTime Function() now;

  static const _pad = AppSpacing.sm + 2;

  /// 4:3, landscape: a phone photo of a pot crops well, and a missing
  /// photo leaves a smaller gap than a square would.
  static const _photoAspect = 4 / 3;

  /// The text block under the photo: one line of name, one of scientific
  /// name, one of date, at the reader's text size.
  static double infoHeight(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle s) => scaler.scale(s.fontSize!) * (s.height ?? 1.3);
    return _pad * 2 +
        line(_nameStyle) +
        AppSpacing.xs +
        line(_latinStyle) +
        AppSpacing.xs +
        line(_dateStyle) +
        // Slack for the text engine's line-height rounding.
        2;
  }

  /// One step under the name, so each card has a single title.
  static final _latinStyle = AppTypography.bodySm.copyWith(fontSize: 12.5);

  /// One step under the scientific name, so line 3 reads as a footnote.
  static final _dateStyle = AppTypography.meta.copyWith(fontSize: 11);

  static final _nameStyle = AppTypography.body.copyWith(
    fontWeight: FontWeight.w600,
    height: 1.3,
  );

  /// The scientific name, unless the plant has no common name and the two
  /// are the same text.
  String? get _latin {
    final s = plant.scientificName.trim();
    if (s.isEmpty || s.toLowerCase() == plant.name.trim().toLowerCase()) {
      return null;
    }
    return s;
  }

  @override
  Widget build(BuildContext context) {
    void openActions() => unawaited(_showPlantActions(context, plant));

    // Remove is also a semantics action, so a screen reader reaches it
    // without the gesture (docs/rules/flutter.md).
    return Semantics(
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Remove'): openActions,
      },
      child: GestureDetector(
        onLongPress: () {
          Feedback.forLongPress(context);
          openActions();
        },
        child: _card(context),
      ),
    );
  }

  Widget _card(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final url = plant.imageUrl;
    final hasImage = url != null && url.isNotEmpty;
    final latin = _latin;

    // CanopyCard paints its edge under the content, so a full-bleed photo
    // would cover it at the top and sides. Draw the same edge again on top.
    return CanopyCard(
      padding: EdgeInsets.zero,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppSpacing.rMd),
          border: Border.all(color: ext.line),
        ),
        child: _cardBody(context, cs, hasImage ? url : null, latin),
      ),
    );
  }

  Widget _cardBody(
    BuildContext context,
    ColorScheme cs,
    String? url,
    String? latin,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: _photoAspect,
          child: url != null
              ? ApiImage(
                  url: url,
                  fit: BoxFit.cover,
                  placeholder: (_, _) => _placeholder(context),
                  errorWidget: (_, _, _) => _placeholder(context),
                )
              : _placeholder(context),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(_pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  plant.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _nameStyle.copyWith(color: cs.onSurface),
                ),
                const SizedBox(height: AppSpacing.xs),
                // Always two lines above the date, so every card in a row
                // keeps the same rhythm.
                Text(
                  latin ?? 'No common name',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _latinStyle.copyWith(
                    color: latin == null ? ext.ink3 : ext.ink2,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Added ${_addedLabel(plant.timestamp, now())}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _dateStyle.copyWith(
                    color: ext.ink3,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// No photo (or one that failed): the same quiet green field on every
  /// card, with a faint leaf, so the slot still reads as the picture and
  /// the names lead. Real photos bring the variety.
  Widget _placeholder(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final base = dark ? ext.surface2 : ext.ground;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(
              ext.leaf.withValues(alpha: dark ? 0.09 : 0.18),
              base,
            ),
            Color.alphaBlend(
              ext.leaf.withValues(alpha: dark ? 0.05 : 0.13),
              base,
            ),
          ],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, box) => Center(
          child: Icon(
            LucideIcons.leaf,
            size: box.maxHeight * 0.2,
            color: ext.leaf.withValues(alpha: dark ? 0.3 : 0.45),
          ),
        ),
      ),
    );
  }
}

/// The long-press sheet of a kept plant: "Remove", then a confirmation.
Future<void> _showPlantActions(BuildContext context, Plant plant) async {
  final remove = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (sheetContext) => SafeArea(
      child: ListTile(
        key: CollectionScreen.removeActionKey,
        leading: Icon(
          LucideIcons.trash2,
          color: Theme.of(sheetContext).colorScheme.error,
        ),
        title: const Text('Remove'),
        onTap: () => Navigator.of(sheetContext).pop(true),
      ),
    ),
  );
  if (remove != true || !context.mounted) return;
  final confirmed = await _confirmRemove(context, plant);
  if (confirmed != true || !context.mounted) return;

  final messenger = ScaffoldMessenger.maybeOf(context);
  final decisions = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(scanDecisionsProvider);
  try {
    // ignore: deprecated_member_use_from_same_package
    await decisions.removeLegacyPlant(plant);
  } catch (e) {
    debugPrint('[COLLECTION] Remove failed: ${e.runtimeType}');
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          apiErrorMessage(e) ?? "Couldn't remove the plant. Try again.",
        ),
      ),
    );
  }
}

/// "Remove `name` from My Plants?" with Remove / Cancel, in-app.
Future<bool?> _confirmRemove(BuildContext context, Plant plant) {
  return showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          0,
          AppSpacing.md,
          AppSpacing.md,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Remove ${plant.name} from My Plants?',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.md),
            FilledButton(
              key: CollectionScreen.removeConfirmKey,
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.error,
                foregroundColor: theme.colorScheme.onError,
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: () => Navigator.of(sheetContext).pop(true),
              child: const Text('Remove'),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: () => Navigator.of(sheetContext).pop(false),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    },
  );
}

class _AddCard extends StatelessWidget {
  const _AddCard({required this.ext});

  final GreenThumbExtension ext;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppSpacing.rMd);

    // A slot the size of a plant card, on the lowest surface with a thin
    // edge and no photo, so it never reads as one more plant.
    // The house card shadow, so the slot sits in the grid as a card.
    return DecoratedBox(
      decoration: BoxDecoration(borderRadius: radius, boxShadow: ext.shadow1),
      child: Material(
        color: ext.surface2,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: ext.line),
        ),
        child: InkWell(
          onTap: () => context.push(AppRoutes.camera),
          borderRadius: radius,
          splashColor: ext.leaf.withValues(alpha: 0.10),
          highlightColor: ext.leaf.withValues(alpha: 0.06),
          // The same geometry as a plant card: the mark where a photo's leaf
          // sits, the label where a name sits, so the row lines up.
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: _PlantCard._photoAspect,
                child: Center(
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: ext.leaf.withValues(alpha: 0.16),
                    ),
                    child: Icon(LucideIcons.camera, size: 22, color: ext.ink2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(_PlantCard._pad),
                child: Text(
                  'Identify a plant',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _PlantCard._nameStyle.copyWith(
                    color: ext.leaf,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The round mark above an empty or signed-out message.
class _EmptyMark extends StatelessWidget {
  const _EmptyMark({required this.icon, required this.ext});

  final IconData icon;
  final GreenThumbExtension ext;

  @override
  Widget build(BuildContext context) => Container(
    width: 88,
    height: 88,
    decoration: BoxDecoration(
      color: ext.surface2,
      shape: BoxShape.circle,
      border: Border.all(color: ext.line),
    ),
    child: Icon(icon, size: 40, color: ext.leaf),
  );
}

/// A message with no list under it: a mark, a heading, one or two lines,
/// and an optional action. It sits a little above centre, where the eye
/// lands, rather than in the exact middle of a tall screen.
class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.title,
    required this.body,
    required this.ext,
    this.action,
  });

  final IconData icon;
  final String title;
  final String body;
  final GreenThumbExtension ext;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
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
              _EmptyMark(icon: icon, ext: ext),
              const SizedBox(height: AppSpacing.lg),
              Text(
                title,
                textAlign: TextAlign.center,
                style: AppTypography.h2.copyWith(color: cs.onSurface),
              ),
              const SizedBox(height: AppSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Text(
                  body,
                  textAlign: TextAlign.center,
                  style: AppTypography.body.copyWith(color: ext.ink2),
                ),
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

/// Empty state shown when the user has no identified plants yet.
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.ext});

  final GreenThumbExtension ext;

  @override
  Widget build(BuildContext context) => _Message(
    icon: LucideIcons.sprout,
    title: 'No plants yet',
    body:
        'Take a photo of a plant to learn its name.\nThe ones you keep live here.',
    ext: ext,
    action: ClayButton(
      label: 'Identify a plant',
      icon: LucideIcons.camera,
      onPressed: () => context.push(AppRoutes.camera),
    ),
  );
}
