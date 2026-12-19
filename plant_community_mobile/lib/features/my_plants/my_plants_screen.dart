import 'dart:async';
import 'dart:ui' show PathMetric;

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/constants/app_spacing.dart';
import '../../core/routing/app_router.dart';
import '../../core/routing/main_shell.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/green_thumb_extension.dart';
import '../../services/auth_service.dart';
import '../../shared/widgets/clay_button.dart';
import '../scan/scan_decisions.dart';
import '../scan/scan_job_api.dart';
import 'models/my_plant.dart';
import 'providers.dart';
import 'widgets/needs_care_strip.dart';
import 'widgets/new_scans_strip.dart';
import 'widgets/plant_grid_card.dart';

/// The My Plants tab (mockup frame 1), on the server's mirror with this
/// phone's queued changes laid over it ([myPlantsProvider]): the large
/// title with the sync badge, search, "Needs care today", the plant grid,
/// then the scans still waiting for keep or dismiss.
///
/// It also shows each rejected change once ([rejectionNoticesProvider]),
/// acking a notice only as its SnackBar is shown, so one that arrived while
/// the tab was closed is shown the next time it opens.
class MyPlantsScreen extends ConsumerStatefulWidget {
  const MyPlantsScreen({super.key, this.now});

  /// The clock for the undecided cards' countdown; defaults to
  /// [DateTime.now]. Injected by tests.
  final DateTime Function()? now;

  @override
  ConsumerState<MyPlantsScreen> createState() => _MyPlantsScreenState();
}

class _MyPlantsScreenState extends ConsumerState<MyPlantsScreen> {
  final _search = TextEditingController();

  /// Rejections whose SnackBar has appeared (and been acked).
  final _displayed = <String>{};

  /// The rejection handed to the messenger and not on screen yet. The
  /// messenger only queues it: another SnackBar may be up, and
  /// `clearSnackBars` drops a queued bar without completing `closed`.
  String? _queued;

  /// The rejection on screen now; the next one waits for it to close.
  String? _onScreen;

  late final AppLifecycleListener _lifecycle;
  String _query = '';

  @override
  void initState() {
    super.initState();
    ref.listenManual<List<RejectionNotice>>(rejectionNoticesProvider, (
      prev,
      next,
    ) {
      // The list is rebuilt on every outbox snapshot; only a change in
      // which notices are waiting is news.
      final ids = [for (final n in next) n.actionId];
      final was = [for (final n in prev ?? const []) n.actionId];
      if (!listEquals(ids, was)) _checkRejections(requeue: true);
    });
    _lifecycle = AppLifecycleListener(
      onResume: () => _checkRejections(requeue: true),
    );
    _checkRejections();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _search.dispose();
    super.dispose();
  }

  /// Shows waiting rejections one at a time. A notice is acked only when
  /// its SnackBar appears ([_RejectionMessage]), never when it is queued,
  /// so one the messenger drops stays unseen and shows again: the next time
  /// the waiting notices change, the app resumes, or the tab mounts.
  /// [requeue] re-sends a queued notice that never appeared. If it was
  /// only waiting, the copy that appears second removes itself.
  ///
  /// After the frame: the listener can fire during a build, and a provider
  /// must not change there (ack does).
  void _checkRejections({bool requeue = false}) {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted || _onScreen != null) return;
        final waiting = [
          for (final n in ref.read(rejectionNoticesProvider))
            if (!_displayed.contains(n.actionId)) n,
        ];
        final queued = _queued;
        if (queued != null) {
          final still = waiting.where((n) => n.actionId == queued).firstOrNull;
          if (still == null) {
            _queued = null;
          } else {
            if (requeue) _queue(still);
            return;
          }
        }
        final next = waiting.firstOrNull;
        if (next != null) _queue(next);
      })
      ..ensureVisualUpdate();
  }

  void _queue(RejectionNotice notice) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    _queued = notice.actionId;
    final bar = messenger.showSnackBar(
      SnackBar(
        content: _RejectionMessage(notice: notice, onShown: _onRejectionShown),
      ),
    );
    unawaited(
      bar.closed.then((_) {
        if (_onScreen == notice.actionId) _onScreen = null;
        if (mounted) _checkRejections();
      }),
    );
  }

  /// False when this notice already appeared: the caller is a re-sent copy
  /// and removes itself.
  bool _onRejectionShown(String actionId) {
    if (!mounted || !_displayed.add(actionId)) return false;
    if (_queued == actionId) _queued = null;
    _onScreen = actionId;
    unawaited(ref.read(seenRejectionsProvider.notifier).ack(actionId));
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final uid = ref.watch(currentUserIdProvider);

    // No toolbar: the large title is the first thing in the page and
    // scrolls away with the plants (owner decision, Cook round 3).
    return Scaffold(
      body: SafeArea(
        child: uid == null || uid.isEmpty
            ? _WithTitle(ext: ext, child: const MyPlantsSignInPrompt())
            : switch (ref.watch(myPlantsProvider)) {
                AsyncValue(:final value?) => _body(context, ext, value),
                // firestore.rules refuse a sign-in whose email is not
                // verified (todo 707), so "check your connection" would be
                // the wrong advice for that account.
                AsyncError(:final error) => _WithTitle(
                  ext: ext,
                  child: _isPermissionDenied(error)
                      ? _Message(
                          icon: LucideIcons.mailCheck,
                          title: 'Verify your email to see your plants',
                          body:
                              'Open the link we emailed you, then finish '
                              'signing in.',
                          ext: ext,
                        )
                      : _Message(
                          icon: LucideIcons.cloudOff,
                          title: "Couldn't load your plants",
                          body: 'Check your connection and try again.',
                          ext: ext,
                        ),
                ),
                _ => _WithTitle(
                  ext: ext,
                  child: const Center(child: CircularProgressIndicator()),
                ),
              },
      ),
    );
  }

  Widget _body(
    BuildContext context,
    GreenThumbExtension ext,
    MyPlantsView view,
  ) {
    final (plants, :fromCache, :hasPending) = view;
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty
        ? plants
        : [
            for (final p in plants)
              if (p.commonName.toLowerCase().contains(q) ||
                  p.scientificName.toLowerCase().contains(q))
                p,
          ];
    final due = [
      for (final i in ref.watch(needsCareTodayProvider))
        if (i.task.type == CareType.watering) i,
    ];
    // A fetch error (offline) hides the section; the grid still shows. A
    // scan whose keep is queued here is no longer waiting for a decision.
    final undecidedAsync = ref.watch(undecidedScansProvider);
    final keeping = ref.watch(pendingKeptScansProvider);
    final undecided = undecidedAsync.hasError
        ? const <ScanJob>[]
        : [
            for (final j in undecidedAsync.value ?? const <ScanJob>[])
              if (!keeping.contains(j.id)) j,
          ];
    final now = widget.now ?? DateTime.now;
    final pad = ext.padScreen;

    return UndecidedMinuteClock(
      now: now,
      jobs: undecided,
      builder: (context, cards) => RefreshIndicator.adaptive(
        onRefresh: () => _refreshUndecided(ref),
        child: CustomScrollView(
          // Pull to refresh works even when the content is short.
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: _LargeTitle(
                ext: ext,
                badge: _SyncBadge(
                  fromCache: fromCache,
                  hasPending: hasPending,
                  ext: ext,
                ),
              ),
            ),
            if (plants.isEmpty && cards.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: MainShell.fabClearanceOf(context),
                  child: _EmptyState(ext: ext),
                ),
              )
            else ...[
              if (plants.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(pad, AppSpacing.sm, pad, 0),
                  sliver: SliverToBoxAdapter(
                    child: _SearchField(
                      controller: _search,
                      ext: ext,
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                ),
              if (due.isNotEmpty) ...[
                _SectionHeader(
                  title: 'Needs care today',
                  ext: ext,
                  trailing: _LinkText(
                    label: 'See all',
                    onTap: () => _openCare(context),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: pad),
                  sliver: SliverToBoxAdapter(
                    child: NeedsCareStrip(
                      items: due,
                      onOpen: () => _openCare(context),
                    ),
                  ),
                ),
              ],
              if (plants.isNotEmpty) ...[
                _SectionHeader(
                  title: 'Your plants',
                  ext: ext,
                  trailing: Text(
                    '${shown.length}',
                    style: AppTypography.bodySm.copyWith(
                      color: ext.ink3,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (shown.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 0, pad, AppSpacing.md),
                    sliver: SliverToBoxAdapter(
                      child: Text(
                        'No plants match “${_query.trim()}”.',
                        style: AppTypography.bodySm.copyWith(color: ext.ink2),
                      ),
                    ),
                  ),
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: pad),
                  sliver: SliverLayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 12.0;
                      final cell = (constraints.crossAxisExtent - gap) / 2;
                      return SliverGrid(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          mainAxisSpacing: gap,
                          crossAxisSpacing: gap,
                          // The 4:3 photo plus the text block, which grows
                          // with the reader's text size.
                          mainAxisExtent:
                              cell / PlantGridCard.photoAspect +
                              PlantGridCard.infoHeight(context),
                        ),
                        delegate: SliverChildListDelegate([
                          for (final p in shown)
                            PlantGridCard(p, key: ValueKey(p.uuid)),
                          _ScanNewTile(ext: ext),
                        ]),
                      );
                    },
                  ),
                ),
              ],
              if (cards.isNotEmpty) ...[
                _SectionHeader(
                  title: 'New scans',
                  ext: ext,
                  trailing: Text(
                    'Keep or dismiss',
                    style: AppTypography.bodySm.copyWith(color: ext.ink3),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: pad),
                  sliver: SliverList.separated(
                    itemCount: cards.length,
                    separatorBuilder: (_, _) => SizedBox(height: ext.gapY),
                    itemBuilder: (context, i) => UndecidedScanCard(
                      key: ValueKey(cards[i].id),
                      job: cards[i],
                      now: now,
                    ),
                  ),
                ),
              ],
              // The FAB clearance belongs at the end, so the last row
              // scrolls clear of the floating button.
              SliverPadding(
                padding:
                    EdgeInsets.only(bottom: pad) +
                    MainShell.fabClearanceOf(context),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The care list (`/my-plants/care`, built in a later task).
  static void _openCare(BuildContext context) =>
      GoRouter.maybeOf(context)?.go('${AppRoutes.myPlants}/care');

  /// Pull to refresh: refetches the undecided list (a scan finished on
  /// another device, say). A failure only hides the section.
  static Future<void> _refreshUndecided(WidgetRef ref) async {
    ref.invalidate(undecidedScansProvider);
    try {
      await ref.read(undecidedScansProvider.future);
    } catch (e) {
      debugPrint('[MY_PLANTS] Undecided refresh failed: ${e.runtimeType}');
    }
  }
}

/// "My Plants", large and left-aligned at the top of the page, with the
/// sync badge at its end.
class _LargeTitle extends StatelessWidget {
  const _LargeTitle({required this.ext, this.badge});

  final GreenThumbExtension ext;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        ext.padScreen,
        AppSpacing.md,
        ext.padScreen,
        AppSpacing.xs,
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
          ?badge,
        ],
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

/// Small pill for the sync state: "Offline" while the mirror comes from the
/// cache only (pending changes or not), "Syncing…" while online with changes
/// the server has not applied, nothing when both are settled.
class _SyncBadge extends StatelessWidget {
  const _SyncBadge({
    required this.fromCache,
    required this.hasPending,
    required this.ext,
  });

  final bool fromCache;
  final bool hasPending;
  final GreenThumbExtension ext;

  @override
  Widget build(BuildContext context) {
    final IconData icon;
    final String label;
    // Offline wins: changes made offline are pending too, and "Syncing…"
    // would claim a connection the phone does not have.
    if (fromCache) {
      icon = LucideIcons.cloudOff;
      label = 'Offline';
    } else if (hasPending) {
      icon = LucideIcons.refreshCw;
      label = 'Syncing…';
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

/// "Search your plants": filters the grid by common or scientific name.
class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.ext,
    required this.onChanged,
  });

  final TextEditingController controller;
  final GreenThumbExtension ext;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: ext.line),
    );
    return TextField(
      controller: controller,
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      style: AppTypography.body.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
      ),
      decoration: InputDecoration(
        hintText: 'Search your plants',
        hintStyle: AppTypography.body.copyWith(color: ext.ink3),
        prefixIcon: Icon(LucideIcons.search, size: 18, color: ext.ink3),
        filled: true,
        fillColor: ext.surface2,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(color: ext.line2, width: 1.5),
        ),
      ),
    );
  }
}

/// A section title with something on its right: a link or a count.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    required this.ext,
    required this.trailing,
  });

  final String title;
  final GreenThumbExtension ext;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        ext.padScreen,
        AppSpacing.lg,
        ext.padScreen,
        AppSpacing.sm + 2,
      ),
      sliver: SliverToBoxAdapter(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: AppTypography.h3.copyWith(
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Flexible(child: trailing),
          ],
        ),
      ),
    );
  }
}

/// "See all": a text link with a 44 pt target.
class _LinkText extends StatelessWidget {
  const _LinkText({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      foregroundColor: Theme.of(context).colorScheme.primary,
      textStyle: AppTypography.bodySm.copyWith(fontWeight: FontWeight.w500),
    ),
    child: Text(label),
  );
}

/// The last grid tile: a dashed slot that opens the camera, so it never
/// reads as one more plant.
class _ScanNewTile extends StatelessWidget {
  const _ScanNewTile({required this.ext});

  final GreenThumbExtension ext;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppSpacing.rMd);
    return CustomPaint(
      foregroundPainter: _DashedEdge(color: ext.line2, radius: AppSpacing.rMd),
      child: Material(
        color: ext.surface2.withValues(alpha: 0.45),
        borderRadius: radius,
        child: InkWell(
          onTap: () => context.push(AppRoutes.camera),
          borderRadius: radius,
          splashColor: ext.leaf.withValues(alpha: 0.10),
          highlightColor: ext.leaf.withValues(alpha: 0.06),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: cs.surface,
                    ),
                    child: Icon(
                      LucideIcons.scanLine,
                      size: 18,
                      color: cs.primary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Scan a new plant',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.body.copyWith(
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A 1.5 px dashed rounded edge.
class _DashedEdge extends CustomPainter {
  const _DashedEdge({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(0.75),
          Radius.circular(radius),
        ),
      );
    const dash = 5.0, gap = 4.0;
    for (final PathMetric metric in path.computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += dash + gap) {
        canvas.drawPath(metric.extractPath(d, d + dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedEdge old) =>
      old.color != color || old.radius != radius;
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
/// The signed-out state of every My Plants page (the list, a plant, Care):
/// a plant page or the Care list reached from an old care push or a
/// leftover reminder after sign-out says this, never "removed" or "nothing
/// due". The pages gate themselves; the router does not redirect them.
class MyPlantsSignInPrompt extends StatelessWidget {
  const MyPlantsSignInPrompt({super.key});

  @override
  Widget build(BuildContext context) => _Message(
    icon: LucideIcons.user,
    title: 'Sign in to see your plants',
    body:
        'Your plants sync across devices and stay available '
        'offline once you sign in.',
    ext: context.canopy,
    action: ClayButton(
      label: 'Sign in',
      icon: LucideIcons.logIn,
      onPressed: () => context.push(AppRoutes.login),
    ),
  );
}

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

/// Empty state shown when the user has no plants yet.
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

/// A rejection's SnackBar text. The messenger builds a SnackBar's content
/// only once it is on screen, so this is where a notice counts as shown.
class _RejectionMessage extends StatefulWidget {
  const _RejectionMessage({required this.notice, required this.onShown});

  final RejectionNotice notice;
  final bool Function(String actionId) onShown;

  @override
  State<_RejectionMessage> createState() => _RejectionMessageState();
}

class _RejectionMessageState extends State<_RejectionMessage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!widget.onShown(widget.notice.actionId)) {
        ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();
      }
    });
  }

  @override
  Widget build(BuildContext context) => Text(widget.notice.message);
}
