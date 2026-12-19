import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../services/auth_service.dart';
import '../data/my_plants_view.dart';
import '../data/pending_actions.dart';
import '../models/my_plant.dart';
import '../widgets/day_rollover.dart';
import '../widgets/due_row.dart';
import '../widgets/log_care.dart';
import '../widgets/rejection_snack_bars.dart';

/// The Care list (mockup screen 3) at `/my-plants/care`: three tabs,
///
/// - **Today · N**: what is late (in berry) and what is due today, each
///   with a check box that logs it with the undo window;
/// - **Upcoming**: due in 1–7 days ("This week") and 8–14 ("Later");
/// - **Done**: the watering and feeding logged in the last 7 days.
///
/// Tapping a row opens the plant's card with a plain fade. Like the tab,
/// the day buckets are rebuilt at local midnight and on resume.
class CareListScreen extends ConsumerStatefulWidget {
  const CareListScreen({super.key, this.initialTab = 0, this.now});

  /// 0 Today, 1 Upcoming, 2 Done.
  final int initialTab;

  /// The clock for due copy and the midnight refresh; defaults to
  /// [myPlantsClockProvider]. Injected by tests.
  final DateTime Function()? now;

  static const _tabNames = ['today', 'upcoming', 'done'];

  /// The tab `?tab=today|upcoming|done` asks for; Today otherwise.
  static int tabOf(Uri uri) {
    final i = _tabNames.indexOf(uri.queryParameters['tab'] ?? '');
    return i < 0 ? 0 : i;
  }

  /// The segment of tab [name] (`today`, `upcoming`, `done`).
  static Key tabKey(String name) => ValueKey('care-tab-$name');

  /// The rows of group [name]: `late`, `today`, `week`, `later`, `done`.
  static Key groupKey(String name) => ValueKey('care-group-$name');

  @override
  ConsumerState<CareListScreen> createState() => _CareListScreenState();
}

/// A checked row on its way out: shown where it was while it slides away.
class _Leaving {
  _Leaving(this.due, this.index, this.timer);

  final DueCare due;
  final int index;
  final Timer timer;
}

const _leaveDuration = Duration(milliseconds: 260);

String _keyOf(DueCare d) => '${d.plant.uuid}/${d.task.taskType}';

class _CareListScreenState extends ConsumerState<CareListScreen>
    with RejectionSnackBars, DayRollover {
  late int _tab = widget.initialTab.clamp(0, 2);
  final _leaving = <String, _Leaving>{};

  DateTime _now() {
    final DateTime Function() clock =
        widget.now ?? ref.read(myPlantsClockProvider);
    return clock();
  }

  @override
  void initState() {
    super.initState();
    startDayRollover(_now);
    listenForRejections();
  }

  @override
  void dispose() {
    for (final l in _leaving.values) {
      l.timer.cancel();
    }
    super.dispose();
  }

  void _select(int tab) {
    if (tab == _tab) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _tab = tab);
  }

  void _close() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRoutes.collection);
    }
  }

  /// No morph extra: the card fades in.
  void _open(MyPlant plant) => context.push(myPlantPath(plant.uuid));

  /// The check box: logs it (the overlay moves it to Done at once) and, when
  /// motion is on, keeps the row in place for its slide out.
  void _check(DueCare due, int index) {
    final key = _keyOf(due);
    if (!MediaQuery.disableAnimationsOf(context)) {
      _leaving.remove(key)?.timer.cancel();
      _leaving[key] = _Leaving(
        due,
        index,
        Timer(_leaveDuration, () {
          if (mounted) setState(() => _leaving.remove(key));
        }),
      );
    }
    setState(() {});
    logDueCare(
      context,
      ref,
      due,
      onUndo: () {
        if (mounted) setState(() => _leaving.remove(key)?.timer.cancel());
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final uid = ref.watch(currentUserIdProvider);
    final view = ref.watch(myPlantsViewProvider);
    final Widget content;
    if (uid == null || uid.isEmpty) {
      content = const _Message(
        icon: LucideIcons.user,
        title: 'Sign in to see your care list',
      );
    } else if (!view.loaded) {
      content = view.error != null
          ? const _Message(
              icon: LucideIcons.cloudOff,
              title: "Couldn't load your plants",
              body: 'Check your connection and try again.',
            )
          : const Center(child: CircularProgressIndicator());
    } else {
      content = _list(context, view);
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _TopBar(onBack: _close),
            const _Title(),
            if (view.loaded)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  context.canopy.padScreen,
                  AppSpacing.xs,
                  context.canopy.padScreen,
                  AppSpacing.xs,
                ),
                child: _Segments(
                  selected: _tab,
                  labels: [
                    'Today · ${view.dueToday.length}',
                    'Upcoming',
                    'Done',
                  ],
                  semanticLabels: [
                    'Today, ${view.dueToday.length} due',
                    'Upcoming',
                    'Done',
                  ],
                  onSelect: _select,
                ),
              ),
            Expanded(child: content),
          ],
        ),
      ),
    );
  }

  Widget _list(BuildContext context, MyPlantsView view) {
    final now = _now();
    final pad = context.canopy.padScreen;
    final List<Widget> groups;
    switch (_tab) {
      case 0:
        final today = [...view.dueToday];
        final shown = {for (final d in today) _keyOf(d)};
        final leaving = _leaving.values.toList()
          ..sort((a, b) => a.index.compareTo(b.index));
        final leavingKeys = <String>{};
        for (final l in leaving) {
          final k = _keyOf(l.due);
          // Undone: the overlay is gone, so the row is back in the list.
          if (shown.contains(k)) continue;
          today.insert(l.index.clamp(0, today.length), l.due);
          leavingKeys.add(k);
        }
        int at(DueCare d) => daysUntil(d.task.scheduledDate, now);
        groups = [
          _group(
            'late',
            'Late',
            [
              for (final d in today)
                if (at(d) < 0) d,
            ],
            today,
            leavingKeys,
          ),
          _group(
            'today',
            'Today',
            [
              for (final d in today)
                if (at(d) >= 0) d,
            ],
            today,
            leavingKeys,
          ),
        ];
        if (view.dueToday.isEmpty && leavingKeys.isEmpty) {
          return const _Message(
            icon: LucideIcons.sprout,
            title: 'Nothing due today',
            body: 'What comes next is under Upcoming.',
          );
        }
      case 1:
        int at(DueCare d) => daysUntil(d.task.scheduledDate, now);
        groups = [
          _group('week', 'This week', [
            for (final d in view.upcoming)
              if (at(d) <= 7) d,
          ]),
          _group('later', 'Later', [
            for (final d in view.upcoming)
              if (at(d) > 7) d,
          ]),
        ];
        if (view.upcoming.isEmpty) {
          return const _Message(
            icon: LucideIcons.calendar,
            title: 'Nothing due in the next two weeks',
          );
        }
      default:
        if (view.doneRecently.isEmpty) {
          return const _Message(
            icon: LucideIcons.check,
            title: 'Nothing logged this week',
            body: 'Tick a plant under Today and it shows here.',
          );
        }
        groups = [
          _Group(
            key: CareListScreen.groupKey('done'),
            title: null,
            children: [
              for (final d in view.doneRecently)
                DueRow.done(
                  key: ValueKey('care-done-${d.entry.uuid}'),
                  plant: d.plant,
                  entry: d.entry,
                  now: _now,
                  onOpen: () => _open(d.plant),
                ),
            ],
          ),
        ];
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(pad, 0, pad, pad + AppSpacing.lg),
      children: groups,
    );
  }

  /// A titled group of due rows; [all] is the Today list the check box
  /// indexes into, and [leaving] the rows sliding out.
  Widget _group(
    String id,
    String title,
    List<DueCare> rows, [
    List<DueCare>? all,
    Set<String> leaving = const {},
  ]) {
    if (rows.isEmpty) return const SizedBox.shrink();
    return _Group(
      key: CareListScreen.groupKey(id),
      title: title,
      children: [
        for (final d in rows)
          if (leaving.contains(_keyOf(d)))
            _LeavingRow(
              key: ValueKey('care-leaving-${_keyOf(d)}'),
              child: DueRow(
                style: DueRowStyle.checkBox,
                plant: d.plant,
                task: d.task,
                now: _now,
              ),
            )
          else
            DueRow(
              key: ValueKey('care-${_keyOf(d)}'),
              style: DueRowStyle.checkBox,
              plant: d.plant,
              task: d.task,
              now: _now,
              onOpen: () => _open(d.plant),
              onDone: all == null
                  ? null
                  : () => _check(
                      d,
                      all
                          .where((x) => !leaving.contains(_keyOf(x)))
                          .toList()
                          .indexOf(d),
                    ),
            ),
      ],
    );
  }
}

/// Back, in the same round 44-pt button as the plant card.
class _TopBar extends StatelessWidget {
  const _TopBar({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: IconButton(
          tooltip: 'Back',
          style: IconButton.styleFrom(
            backgroundColor: ext.surface2.withValues(alpha: 0.9),
            foregroundColor: Theme.of(context).colorScheme.onSurface,
            fixedSize: const Size(44, 44),
          ),
          onPressed: onBack,
          icon: const Icon(LucideIcons.arrowLeft, size: 20),
        ),
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title();

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      context.canopy.padScreen,
      AppSpacing.xs,
      context.canopy.padScreen,
      AppSpacing.sm,
    ),
    child: Semantics(
      header: true,
      child: Text(
        'Care',
        style: AppTypography.display.copyWith(
          fontSize: 30,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    ),
  );
}

/// The three-way switch: a sunken track with the selected segment raised.
/// The raised segment swaps in place (no travel): it changes a few times a
/// visit, and the list below is what the eye follows.
class _Segments extends StatelessWidget {
  const _Segments({
    required this.selected,
    required this.labels,
    required this.semanticLabels,
    required this.onSelect,
  });

  final int selected;
  final List<String> labels;
  final List<String> semanticLabels;
  final ValueChanged<int> onSelect;

  static const _names = CareListScreen._tabNames;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    // Raised reads as lighter than the track: in dark mode surface2 is
    // darker than surface3, so lift the track tone instead.
    final raised = Theme.of(context).brightness == Brightness.dark
        ? Color.alphaBlend(cs.onSurface.withValues(alpha: 0.14), ext.surface3)
        : ext.surface2;
    return LayoutBuilder(
      builder: (context, constraints) => _track(
        context,
        raised: raised,
        reduce: reduce,
        fit: _fitOf(context, constraints.maxWidth),
      ),
    );
  }

  static const _fontSize = 13.5;
  static const _segmentPadX = 6.0;

  static TextStyle get _labelStyle => AppTypography.body.copyWith(
    fontSize: _fontSize,
    fontWeight: FontWeight.w600,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  /// One shrink factor for every label, so the tabs read as one size: the
  /// widest label at this text size, fitted to one segment. Shrinking each
  /// label on its own left "Done" huge beside a small "Upcoming".
  double _fitOf(BuildContext context, double width) {
    // Track padding 3 and border 1 each side, then each segment's padding.
    final segment = (width - 8) / labels.length - 2 * _segmentPadX;
    var widest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: _labelStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      if (painter.width > widest) widest = painter.width;
      painter.dispose();
    }
    if (widest <= segment || widest == 0) return 1;
    return segment / widest;
  }

  Widget _track(
    BuildContext context, {
    required Color raised,
    required bool reduce,
    required double fit,
  }) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: ext.surface3,
        borderRadius: BorderRadius.circular(AppSpacing.rTileMd),
        border: Border.all(color: ext.line),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < labels.length; i++)
              Expanded(
                child: Semantics(
                  button: true,
                  selected: i == selected,
                  inMutuallyExclusiveGroup: true,
                  label: semanticLabels[i],
                  onTap: () => onSelect(i),
                  excludeSemantics: true,
                  child: GestureDetector(
                    key: CareListScreen.tabKey(_names[i]),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSelect(i),
                    child: AnimatedContainer(
                      duration: reduce
                          ? Duration.zero
                          : const Duration(milliseconds: 160),
                      curve: Curves.easeOutCubic,
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: _segmentPadX,
                      ),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: i == selected
                            ? raised
                            : raised.withValues(alpha: 0),
                        borderRadius: BorderRadius.circular(AppSpacing.rTileSm),
                        boxShadow: i == selected ? ext.shadow1 : const [],
                      ),
                      // FittedBox stays as a guard against rounding.
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          labels[i],
                          maxLines: 1,
                          style: _labelStyle.copyWith(
                            fontSize: _fontSize * fit,
                            color: i == selected ? cs.onSurface : ext.ink3,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// "LATE" over its rows.
class _Group extends StatelessWidget {
  const _Group({super.key, required this.title, required this.children});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final title = this.title;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              2,
              AppSpacing.md,
              2,
              AppSpacing.sm,
            ),
            child: Semantics(
              header: true,
              child: Text(
                title.toUpperCase(),
                semanticsLabel: title,
                style: AppTypography.body.copyWith(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.13,
                  color: context.canopy.ink3,
                ),
              ),
            ),
          )
        else
          const SizedBox(height: AppSpacing.sm),
        for (final c in children)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: c,
          ),
      ],
    );
  }
}

/// A checked row sliding out toward Done: it moves right and fades while
/// its space closes, so the rows below rise into place.
class _LeavingRow extends StatelessWidget {
  const _LeavingRow({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: _leaveDuration,
        curve: Curves.easeInCubic,
        child: child,
        builder: (context, t, child) => ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: 1 - Curves.easeInOut.transform(t),
            child: Opacity(
              opacity: 1 - t,
              child: Transform.translate(
                offset: Offset(48 * t, 0),
                child: child,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// An empty or failed state: an icon, a line and maybe a second one.
class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.title, this.body});

  final IconData icon;
  final String title;
  final String? body;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final body = this.body;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        ext.padScreen,
        AppSpacing.xl2,
        ext.padScreen,
        AppSpacing.lg,
      ),
      children: [
        Icon(icon, size: 28, color: ext.ink3),
        const SizedBox(height: AppSpacing.sm),
        Text(
          title,
          textAlign: TextAlign.center,
          style: AppTypography.h3.copyWith(
            fontSize: 18,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        if (body != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            body,
            textAlign: TextAlign.center,
            style: AppTypography.bodySm.copyWith(color: ext.ink3),
          ),
        ],
      ],
    );
  }
}
