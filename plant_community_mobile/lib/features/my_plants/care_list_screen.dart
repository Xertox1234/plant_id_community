import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/constants/app_spacing.dart';
import '../../core/routing/app_router.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/green_thumb_extension.dart';
import '../../services/auth_service.dart';
import '../../shared/widgets/api_image.dart';
import 'models/my_plant.dart';
import 'my_plants_screen.dart' show MyPlantsSignInPrompt;
import 'providers.dart';
import 'widgets/plant_grid_card.dart';

enum CareTab { today, upcoming, done }

/// `?tab=today|upcoming|done`; anything else (or nothing) is Today.
CareTab careTabFromParam(String? raw) => CareTab.values.firstWhere(
  (t) => t.name == raw,
  orElse: () => CareTab.today,
);

/// How long a check can be undone, and so how long its write is held.
const careUndoWindow = Duration(seconds: 4);

/// Done shows what was logged in this many days.
const careDoneDays = 7;

/// Tasks due within this many days after today are "THIS WEEK".
const _weekDays = 7;

String _lateSubtitle(int lateDays) =>
    lateDays == 1 ? 'was due yesterday' : '$lateDays days ago';

String _verb(CareType t) => t == CareType.watering ? 'Water' : 'Fertilize';
String _past(CareType t) => t == CareType.watering ? 'Watered' : 'Fertilized';
IconData _icon(CareType t) =>
    t == CareType.watering ? LucideIcons.droplet : LucideIcons.leaf;

String _dayLabel(DateTime at) => DateFormat('EEE, MMM d').format(at.toLocal());

CareType? _typeOf(String activity) => switch (activity) {
  'watering' => CareType.watering,
  'fertilizing' => CareType.fertilizing,
  _ => null,
};

String _taskKey(String plantUuid, NextTask t) =>
    '$plantUuid|${t.type.name}|${t.due.millisecondsSinceEpoch}';

/// A check made on this page whose write is still held for the Undo window.
class _Hold {
  _Hold({
    required this.key,
    required this.plant,
    required this.type,
    required this.timer,
  });

  final String key;
  final MyPlant plant;
  final CareType type;
  Timer timer;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? bar;
}

/// The care list (mockup frame 3): what is due and what is coming, across
/// all plants, with a delayed-write Undo.
///
/// A check moves the row to Done at once but writes nothing for
/// [careUndoWindow]; Undo cancels the write. Each check owns its own timer
/// (a SnackBar's `closed` is not trusted: `clearSnackBars` elsewhere drops
/// queued bars without completing it), and leaving the page sends every
/// still-held write immediately.
class CareListScreen extends ConsumerStatefulWidget {
  const CareListScreen({super.key, this.initialTab = CareTab.today});

  final CareTab initialTab;

  static const backKey = Key('care-back');

  @override
  ConsumerState<CareListScreen> createState() => _CareListScreenState();
}

class _CareListScreenState extends ConsumerState<CareListScreen> {
  late CareTab _tab = widget.initialTab;
  final _holds = <String, _Hold>{};

  /// Written (or being written); hidden until the server moves the date.
  final _sent = <String>{};

  /// The bar on screen now, if it is ours.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _visibleBar;

  MyPlantsOutbox? _outbox;
  ScaffoldMessengerState? _messenger;

  @override
  void didUpdateWidget(CareListScreen old) {
    super.didUpdateWidget(old);
    if (old.initialTab != widget.initialTab) _tab = widget.initialTab;
  }

  @override
  void dispose() {
    final pending = _holds.values.toList();
    for (final h in pending) {
      h.timer.cancel();
      _write(h);
    }
    _holds.clear();
    // The bar belongs to the app-wide messenger; it must not outlive the
    // rows it undoes. Closed after this frame (the tree is locked now).
    if (_visibleBar != null) {
      final messenger = _messenger;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (messenger != null && messenger.mounted) {
          messenger.removeCurrentSnackBar();
        }
      });
    }
    super.dispose();
  }

  void _check(DueItem item) {
    final key = _taskKey(item.plant.uuid, item.task);
    if (_holds.containsKey(key) || _sent.contains(key)) return;
    unawaited(HapticFeedback.lightImpact());
    _outbox = ref.read(myPlantsOutboxProvider);
    final messenger = _messenger = ScaffoldMessenger.of(context);
    final hold = _Hold(
      key: key,
      plant: item.plant,
      type: item.task.type,
      timer: Timer(careUndoWindow, () => _commit(key)),
    );
    setState(() => _holds[key] = hold);
    messenger.clearSnackBars();
    final bar = hold.bar = messenger.showSnackBar(
      SnackBar(
        duration: careUndoWindow,
        persist: false,
        content: Text(
          '${item.plant.commonName} ${_past(item.task.type).toLowerCase()}',
        ),
        action: SnackBarAction(label: 'Undo', onPressed: () => _undo(key)),
      ),
    );
    _visibleBar = bar;
    unawaited(
      bar.closed.then((_) {
        if (identical(_visibleBar, bar)) _visibleBar = null;
      }),
    );
  }

  void _undo(String key) {
    final hold = _holds.remove(key);
    if (hold == null) return;
    hold.timer.cancel();
    if (mounted) setState(() {});
  }

  void _commit(String key) {
    final hold = _holds.remove(key);
    if (hold == null) return;
    if (mounted) setState(() {});
    _write(hold);
    // Close its bar if it is still the one showing.
    final bar = hold.bar;
    if (bar != null && identical(_visibleBar, bar)) {
      _visibleBar = null;
      bar.close();
    }
  }

  void _write(_Hold hold) {
    _sent.add(hold.key);
    final outbox = _outbox;
    if (outbox == null) return;
    unawaited(
      outbox.logCare(hold.plant.uuid, hold.type).catchError((Object e) {
        debugPrint('[MY_PLANTS] Care log failed: ${e.runtimeType}');
        _sent.remove(hold.key);
        if (mounted) {
          setState(() {});
          _messenger?.showSnackBar(
            const SnackBar(content: Text("Couldn't save that. Try again.")),
          );
        }
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final uid = ref.watch(currentUserIdProvider);
    if (uid == null || uid.isEmpty) {
      return const Scaffold(body: SafeArea(child: MyPlantsSignInPrompt()));
    }
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final view = ref.watch(myPlantsProvider);
    final now = ref.watch(myPlantsTodayProvider);
    final plants = view.value?.$1;
    final due = ref.watch(dueCareProvider);

    final open = [
      for (final i in due)
        if (!_sent.contains(_taskKey(i.plant.uuid, i.task))) i,
    ];
    final visibleCount = open
        .where((i) => !_holds.containsKey(_taskKey(i.plant.uuid, i.task)))
        .length;

    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(ext.padScreen, 8, ext.padScreen, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: ext.surface2,
                    shape: BoxShape.circle,
                    border: Border.all(color: ext.line),
                    boxShadow: ext.shadow1,
                  ),
                  child: IconButton(
                    key: CareListScreen.backKey,
                    tooltip: 'Back',
                    onPressed: () =>
                        GoRouter.maybeOf(context)?.go(AppRoutes.myPlants),
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 44,
                    ),
                    icon: Icon(
                      LucideIcons.chevronLeft,
                      size: 22,
                      color: cs.onSurface,
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                ext.padScreen,
                AppSpacing.md,
                ext.padScreen,
                AppSpacing.sm,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  'Care',
                  style: AppTypography.display.copyWith(color: cs.onSurface),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: ext.padScreen),
              child: _Segments(
                tab: _tab,
                todayCount: visibleCount,
                onSelect: (t) => setState(() => _tab = t),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Expanded(
              child: plants == null
                  ? Center(
                      child: view.hasError
                          ? Text(
                              "Couldn't load your plants.",
                              style: AppTypography.body.copyWith(
                                color: ext.ink3,
                              ),
                            )
                          : const CircularProgressIndicator(),
                    )
                  : _body(context, plants, open, now),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    List<MyPlant> plants,
    List<DueItem> open,
    DateTime now,
  ) {
    final ext = context.canopy;
    final pad = EdgeInsets.fromLTRB(
      ext.padScreen,
      0,
      ext.padScreen,
      AppSpacing.xl,
    );
    final children = switch (_tab) {
      CareTab.today => _today(open),
      CareTab.upcoming => _upcoming(plants, now),
      CareTab.done => _done(plants, now),
    };
    if (children.isEmpty) {
      return Padding(
        padding: pad,
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xl),
            child: Text(
              switch (_tab) {
                CareTab.today => 'Nothing needs care today.',
                CareTab.upcoming => 'Nothing coming up.',
                CareTab.done => 'Nothing logged in the last 7 days.',
              },
              textAlign: TextAlign.center,
              style: AppTypography.body.copyWith(color: ext.ink3),
            ),
          ),
        ),
      );
    }
    return ListView(padding: pad, children: children);
  }

  List<Widget> _today(List<DueItem> open) {
    final late = [
      for (final i in open)
        if (i.lateDays > 0) i,
    ];
    final today = [
      for (final i in open)
        if (i.lateDays <= 0) i,
    ];
    return [..._group('LATE', late), ..._group('TODAY', today)];
  }

  List<Widget> _group(String label, List<DueItem> items) {
    if (items.isEmpty) return const [];
    final allHeld = items.every(
      (i) => _holds.containsKey(_taskKey(i.plant.uuid, i.task)),
    );
    return [
      _Collapse(
        key: ValueKey('care-head-$label'),
        collapsed: allHeld,
        child: _DayLabel(label),
      ),
      for (final i in items)
        _Collapse(
          key: ValueKey('care-row-${_taskKey(i.plant.uuid, i.task)}'),
          collapsed: _holds.containsKey(_taskKey(i.plant.uuid, i.task)),
          child: _TaskRow(
            plant: i.plant,
            type: i.task.type,
            subtitle: i.lateDays > 0
                ? _lateSubtitle(i.lateDays)
                : _everyOrDue(i.plant, i.task.type),
            late: i.lateDays > 0,
            checkState: _holds.containsKey(_taskKey(i.plant.uuid, i.task))
                ? _CheckState.checked
                : _CheckState.open,
            onCheck: () => _check(i),
          ),
        ),
    ];
  }

  String _everyOrDue(MyPlant p, CareType type) {
    final days = type == CareType.watering
        ? p.care.wateringDays
        : p.care.fertilizingDays;
    return days == null ? 'due today' : 'every $days days';
  }

  List<Widget> _upcoming(List<MyPlant> plants, DateTime now) {
    final rows = <(MyPlant, NextTask, int)>[
      for (final p in plants)
        for (final t in p.nextTasks)
          if (!t.awaitingServer && dayOffset(t.due, now) > 0)
            (p, t, dayOffset(t.due, now)),
    ];
    final order = {for (final (i, p) in plants.indexed) p.uuid: i};
    rows.sort((a, b) {
      final byDue = a.$2.due.compareTo(b.$2.due);
      return byDue != 0
          ? byDue
          : order[a.$1.uuid]!.compareTo(order[b.$1.uuid]!);
    });
    Iterable<Widget> section(
      String label,
      Iterable<(MyPlant, NextTask, int)> r,
    ) {
      final list = r.toList();
      if (list.isEmpty) return const [];
      return [
        _DayLabel(label),
        for (final (p, t, _) in list)
          _TaskRow(
            key: ValueKey('care-up-${_taskKey(p.uuid, t)}'),
            plant: p,
            type: t.type,
            subtitle: _dayLabel(t.due),
            late: false,
            checkState: _CheckState.none,
          ),
      ];
    }

    return [
      ...section('THIS WEEK', rows.where((r) => r.$3 <= _weekDays)),
      ...section('LATER', rows.where((r) => r.$3 > _weekDays)),
    ];
  }

  List<Widget> _done(List<MyPlant> plants, DateTime now) {
    final entries = <(MyPlant, CareType, DateTime)>[
      for (final p in plants)
        for (final e in p.recentCare)
          if (e.at != null &&
              _typeOf(e.activity) != null &&
              dayOffset(e.at!, now) >= -careDoneDays)
            (p, _typeOf(e.activity)!, e.at!),
    ];
    final order = {for (final (i, p) in plants.indexed) p.uuid: i};
    entries.sort((a, b) {
      final byAt = b.$3.compareTo(a.$3);
      return byAt != 0 ? byAt : order[a.$1.uuid]!.compareTo(order[b.$1.uuid]!);
    });
    final session = _holds.values.toList().reversed;
    String when(DateTime at) {
      final d = dayOffset(at, now);
      return d == 0
          ? 'today'
          : d == -1
          ? 'yesterday'
          : _dayLabel(at);
    }

    return [
      for (final h in session)
        _TaskRow(
          key: ValueKey('care-done-${h.key}'),
          plant: h.plant,
          type: h.type,
          subtitle: 'just now',
          late: false,
          checkState: _CheckState.checked,
          past: true,
        ),
      for (final (p, type, at) in entries)
        _TaskRow(
          plant: p,
          type: type,
          subtitle: when(at),
          late: false,
          checkState: _CheckState.checked,
          past: true,
        ),
    ];
  }
}

enum _CheckState { none, open, checked }

/// The three-way switch under the title (frame 3's `.seg`).
class _Segments extends StatelessWidget {
  const _Segments({
    required this.tab,
    required this.todayCount,
    required this.onSelect,
  });

  final CareTab tab;
  final int todayCount;
  final ValueChanged<CareTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final labels = {
      CareTab.today: 'Today · $todayCount',
      CareTab.upcoming: 'Upcoming',
      CareTab.done: 'Done',
    };
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: ext.surface3,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ext.line),
      ),
      child: Row(
        children: [
          for (final t in CareTab.values)
            Expanded(
              child: Semantics(
                button: true,
                selected: t == tab,
                child: GestureDetector(
                  key: ValueKey('care-tab-${t.name}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelect(t),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    curve: Curves.easeOut,
                    constraints: const BoxConstraints(minHeight: 44),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: t == tab ? ext.surface2 : Colors.transparent,
                      borderRadius: BorderRadius.circular(11),
                      boxShadow: t == tab ? ext.shadow1 : const [],
                    ),
                    child: Text(
                      labels[t]!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: t == tab ? cs.onSurface : ext.ink3,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DayLabel extends StatelessWidget {
  const _DayLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, AppSpacing.md, 2, AppSpacing.sm),
    child: Semantics(
      header: true,
      child: Text(
        label,
        style: AppTypography.bodySm.copyWith(
          fontWeight: FontWeight.w600,
          color: context.canopy.ink3,
          letterSpacing: 0.2,
        ),
      ),
    ),
  );
}

/// Slides a row shut (and open again on Undo); fully removed once shut.
class _Collapse extends StatefulWidget {
  const _Collapse({super.key, required this.collapsed, required this.child});

  final bool collapsed;
  final Widget child;

  @override
  State<_Collapse> createState() => _CollapseState();
}

class _CollapseState extends State<_Collapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: widget.collapsed ? 0 : 1,
  )..addStatusListener((_) => setState(() {}));

  @override
  void didUpdateWidget(_Collapse old) {
    super.didUpdateWidget(old);
    if (old.collapsed == widget.collapsed) return;
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (reduce) {
      _c.value = widget.collapsed ? 0 : 1;
    } else if (widget.collapsed) {
      _c.reverse();
    } else {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.collapsed && _c.isDismissed) return const SizedBox.shrink();
    final curved = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
    return SizeTransition(
      sizeFactor: curved,
      alignment: Alignment.topCenter,
      child: FadeTransition(opacity: curved, child: widget.child),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.plant,
    required this.type,
    required this.subtitle,
    required this.late,
    required this.checkState,
    this.onCheck,
    this.past = false,
  });

  final MyPlant plant;
  final CareType type;
  final String subtitle;
  final bool late;
  final _CheckState checkState;
  final VoidCallback? onCheck;

  /// A logged entry (Done): "Watered · …" instead of "Water · …".
  final bool past;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final upcoming = checkState == _CheckState.none;
    final label = '${past ? _past(type) : _verb(type)} · $subtitle';
    return Opacity(
      opacity: upcoming ? 0.75 : 1,
      child: Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
          decoration: ext.cardDecoration(
            radius: AppSpacing.rMd,
            borderColor: ext.line,
            borderWidth: 1,
            shadow: const [],
          ),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(13),
                  onTap: () => GoRouter.maybeOf(
                    context,
                  )?.go('${AppRoutes.myPlants}/${plant.uuid}'),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(13),
                          child: SizedBox(
                            width: 48,
                            height: 48,
                            child: plant.photoUrl == null
                                ? PlantAccentTile(uuid: plant.uuid)
                                : ApiImage(
                                    url: plant.photoUrl!,
                                    fit: BoxFit.cover,
                                    placeholder: (_, _) =>
                                        photoPlaceholder(context),
                                    errorWidget: (_, _, _) =>
                                        photoPlaceholder(context),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                plant.commonName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.body.copyWith(
                                  fontWeight: FontWeight.w600,
                                  height: 1.2,
                                  color: cs.onSurface,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Row(
                                children: [
                                  Icon(
                                    _icon(type),
                                    size: 14,
                                    color: late ? ext.berry : ext.ink3,
                                  ),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      label,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTypography.meta.copyWith(
                                        color: late ? ext.berry : ext.ink3,
                                        fontWeight: late
                                            ? FontWeight.w500
                                            : null,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!upcoming) ...[
                const SizedBox(width: AppSpacing.sm),
                _CheckBox(
                  key: ValueKey('care-check-${plant.uuid}-${type.name}'),
                  checked: checkState == _CheckState.checked,
                  label:
                      '${past ? "Logged" : "Mark done:"} ${plant.commonName} ${_verb(type).toLowerCase()}',
                  onTap: checkState == _CheckState.open ? onCheck : null,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The 44 pt box. Press: dims and scales to 0.94 in 100 ms (no overshoot, a
/// routine tap); checked fills with the primary colour and a tick.
class _CheckBox extends StatefulWidget {
  const _CheckBox({
    super.key,
    required this.checked,
    required this.label,
    required this.onTap,
  });

  final bool checked;
  final String label;
  final VoidCallback? onTap;

  @override
  State<_CheckBox> createState() => _CheckBoxState();
}

class _CheckBoxState extends State<_CheckBox> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final on = widget.checked;
    // Its own node (container), enabled with a tap action while open: left
    // to merge, it joined the row's node with no enabled state, and iOS read
    // it as dimmed. Held or sent, it is disabled.
    return Semantics(
      container: true,
      button: true,
      enabled: widget.onTap != null,
      checked: on,
      label: widget.label,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.onTap == null
            ? null
            : (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _pressed && !reduce ? 0.94 : 1,
          duration: const Duration(milliseconds: 100),
          curve: Curves.easeOut,
          child: AnimatedOpacity(
            opacity: _pressed ? 0.75 : 1,
            duration: const Duration(milliseconds: 100),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: on ? cs.primary : ext.surface2,
                borderRadius: BorderRadius.circular(13),
                border: Border.all(
                  color: on ? cs.primary : ext.line2,
                  width: 1.5,
                ),
              ),
              child: Icon(
                LucideIcons.check,
                size: 18,
                color: on ? cs.onPrimary : cs.primary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
