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
import '../../../shared/widgets/api_image.dart';
import '../../scan/scan_job_api.dart';
import '../data/my_plants_outbox.dart';
import '../data/my_plants_view.dart';
import '../data/pending_actions.dart';
import '../models/my_plant.dart';
import '../my_plants_constants.dart';
import '../widgets/card_morph_page.dart';
import '../widgets/health_chip.dart';
import '../widgets/health_history_strip.dart';
import '../widgets/health_sheet.dart';
import '../widgets/interval_stepper.dart';
import '../widgets/plant_tile.dart' show PlantPhoto;
import '../widgets/rejection_snack_bars.dart';
import '../widgets/text_edit_sheet.dart';
import '../widgets/undo_snack_bar.dart';

/// How long stepper taps are gathered into one `set_schedule`.
const _scheduleDebounce = Duration(milliseconds: 600);

/// One plant, expanded (mockup screen 2) at `/my-plants/:uuid`: the photo,
/// its health and the two main actions, what is due, what it likes, its
/// health over time, its schedule and its name and notes.
///
/// Every change goes through the outbox, so it shows at once and works
/// offline. A uuid My Plants does not hold (a reminder for a removed plant)
/// shows a short "not here any more" page.
class PlantScreen extends ConsumerStatefulWidget {
  const PlantScreen({super.key, required this.uuid, this.now});

  final String uuid;

  /// The clock for due labels; defaults to [myPlantsClockProvider].
  final DateTime Function()? now;

  /// The height of the Back / "···" bar.
  static const topBarHeight = 52.0;

  /// The photo's inset from the safe area below the top bar.
  static const _photoInset = EdgeInsets.fromLTRB(14, 6, 14, 0);
  static const _photoAspect = 4 / 3.3;
  static const photoRadius = 26.0;

  /// The page's photo.
  static const photoKey = ValueKey('plant-photo');

  /// Where the photo sits, scrolled to the top, on a [screen] with
  /// [padding] (the safe-area insets): where the card morph's photo lands.
  static Rect photoRectFor(Size screen, EdgeInsets padding) {
    final left = padding.left + _photoInset.left;
    final width = screen.width - padding.horizontal - _photoInset.horizontal;
    return Rect.fromLTWH(
      left,
      padding.top + topBarHeight + _photoInset.top,
      width,
      width / _photoAspect,
    );
  }

  @override
  ConsumerState<PlantScreen> createState() => _PlantScreenState();
}

class _PlantScreenState extends ConsumerState<PlantScreen>
    with RejectionSnackBars {
  late final MyPlantsOutbox _outbox;
  late final AppLifecycleListener _lifecycle;

  /// At the top, a drag down pulls the card to close it (on a morph card).
  late final _scroll = SwipeDownScrollController(
    target: () => mounted ? SwipeDownScope.find(context) : null,
  );

  /// The last plant shown, so the page keeps it while it leaves after
  /// Remove (the overlay drops the plant at once).
  MyPlant? _last;
  bool _removing = false;

  /// Stepper values not sent yet (null: unchanged).
  int? _waterDraft;
  int? _feedDraft;
  Timer? _debounce;

  DateTime _now() {
    final DateTime Function() clock =
        widget.now ?? ref.read(myPlantsClockProvider);
    return clock();
  }

  @override
  void initState() {
    super.initState();
    // Read now: `ref` is unusable in dispose, where a pending stepper change
    // is still sent.
    _outbox = ref.read(myPlantsOutboxProvider);
    // A stepper change still in its debounce is sent at the first sign of
    // leaving: iOS may suspend the app before the timer fires.
    _lifecycle = AppLifecycleListener(
      onInactive: _flushSchedule,
      onHide: _flushSchedule,
    );
    listenForRejections();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    SwipeDownScope.find(context)?.trackScroll(_scroll);
  }

  void _flushSchedule() {
    if (!(_debounce?.isActive ?? false)) return;
    _debounce!.cancel();
    _sendSchedule();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _scroll.dispose();
    if (_debounce?.isActive ?? false) {
      _debounce!.cancel();
      // After the frame's tree work: providers can't change during dispose.
      scheduleMicrotask(_sendSchedule);
    }
    super.dispose();
  }

  void _close() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRoutes.collection);
    }
  }

  // ------------------------------------------------------------- actions

  void _onWater(int days) => _draft(() => _waterDraft = days);

  void _onFeed(int days) => _draft(() => _feedDraft = days);

  void _draft(VoidCallback change) {
    setState(change);
    _debounce?.cancel();
    _debounce = Timer(_scheduleDebounce, () {
      _sendSchedule();
      if (mounted) setState(() {});
    });
  }

  /// Sends the stepper drafts as one `set_schedule`, leaving out a value
  /// stepped back to where it was.
  void _sendSchedule() {
    final care = _last?.care;
    final water = _waterDraft == care?.wateringDays ? null : _waterDraft;
    final feedNow = care?.fertilizingDays ?? fertilizingDaysOff;
    final feed = _feedDraft == feedNow ? null : _feedDraft;
    _waterDraft = null;
    _feedDraft = null;
    if (water == null && feed == null) return;
    _outbox.send(
      SetSchedule(
        plant: widget.uuid,
        wateringDays: water,
        fertilizingDays: feed,
      ),
    );
  }

  void _setReminders(bool on) {
    unawaited(HapticFeedback.selectionClick());
    _outbox.send(SetSchedule(plant: widget.uuid, remindersEnabled: on));
  }

  void _logWatering(MyPlant plant) {
    final id = _outbox.send(
      LogCare(plant: plant.uuid, activity: 'watering'),
      undoWindow: myPlantsUndoWindow,
    );
    unawaited(HapticFeedback.lightImpact());
    showUndoSnackBar(
      context,
      message: 'Watered ${_nameOf(plant)}',
      onUndo: () => _outbox.undo(id),
    );
  }

  Future<void> _setHealth(MyPlant plant) async {
    final status = await HealthSheet.show(context, plant.health.status);
    if (status == null || !mounted) return;
    unawaited(HapticFeedback.selectionClick());
    _outbox.send(SetHealth(plant: plant.uuid, status: status));
  }

  Future<void> _editName(MyPlant plant) async {
    final name = await TextEditSheet.show(
      context,
      title: 'Name',
      initial: plant.commonName,
      maxLength: commonNameMaxLength,
      allowBlank: false,
    );
    if (name == null || name == plant.commonName || !mounted) return;
    _outbox.send(EditPlant(plant: plant.uuid, commonName: name));
  }

  Future<void> _editNotes(MyPlant plant) async {
    final notes = await TextEditSheet.show(
      context,
      title: 'Notes',
      initial: plant.notes,
      maxLength: notesMaxLength,
      multiline: true,
      hint: 'Where it lives, what it likes…',
    );
    if (notes == null || notes == plant.notes || !mounted) return;
    _outbox.send(EditPlant(plant: plant.uuid, notes: notes));
  }

  Future<void> _remove(MyPlant plant) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${_nameOf(plant)}?'),
        content: const Text(
          'Its photos and scans are erased with it. This can’t be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // A stepper change still waiting would only be refused (plant_gone).
    _debounce?.cancel();
    _waterDraft = null;
    _feedDraft = null;
    // The history holds at most 50 entries, and the hero can be an older
    // kept scan's photo: take that scan from the photo URL too.
    final scans = {
      for (final h in plant.healthHistory) ?h.scanUuid,
      for (final r in plant.pendingRescans) r.scanUuid,
      ?ScanJobApi.jobIdFromPhotoUrl(plant.photoUrl),
    };
    final cache = ref.read(privatePhotoCacheProvider);
    setState(() => _removing = true);
    _outbox.send(RemovePlant(plant: plant.uuid));
    for (final id in scans) {
      unawaited(
        evictScanPhotos(cache, id).catchError((Object e) {
          debugPrint('[MY_PLANTS] Photo eviction failed: ${e.runtimeType}');
        }),
      );
    }
    _close();
  }

  // --------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(myPlantsViewProvider);
    final found = view.plantById(widget.uuid);
    if (found != null) _last = found;
    final plant = found ?? (_removing ? _last : null);

    final Widget body;
    if (plant != null) {
      body = _content(context, plant);
    } else if (!view.loaded || view.isFromCache) {
      // Missing from a cache-only snapshot (offline, a fresh install, a
      // cache from before the plant) is not proof it is gone: wait for the
      // server, which may never answer offline.
      body = view.error != null
          ? _NotHere(
              title: "Couldn't load this plant",
              body: 'Check your connection and try again.',
              onBack: _close,
            )
          : const Center(child: CircularProgressIndicator());
    } else {
      body = _NotHere(
        title: "This plant isn't in My Plants any more",
        body: 'It may have been removed on another device.',
        onBack: _close,
      );
    }
    return Scaffold(
      // On a morph card, the card paints the background.
      backgroundColor: MorphProgress.isPresent(context)
          ? Colors.transparent
          : null,
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MorphReveal(
              begin: 0.2,
              end: 0.5,
              child: SizedBox(
                height: PlantScreen.topBarHeight,
                child: _TopBar(
                  onBack: _close,
                  onRemove: plant == null || _removing
                      ? null
                      : () => _remove(plant),
                  onOtherTasks: () => context.push(AppRoutes.garden),
                ),
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context, MyPlant plant) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final now = _now();
    final latin = plant.scientificName.trim();
    final name = _nameOf(plant);
    final showLatin =
        latin.isNotEmpty && latin.toLowerCase() != name.toLowerCase();
    final summary = plant.health.summary.trim();
    final conditions = plant.conditions;
    final pad = ext.padScreen;

    return ListView(
      controller: _scroll,
      padding: EdgeInsets.only(
        bottom: MediaQuery.paddingOf(context).bottom + AppSpacing.xl,
      ),
      children: [
        Padding(
          padding: PlantScreen._photoInset,
          child: MorphHidden(
            child: DecoratedBox(
              key: PlantScreen.photoKey,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(PlantScreen.photoRadius),
                boxShadow: ext.shadow1,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(PlantScreen.photoRadius),
                child: AspectRatio(
                  aspectRatio: PlantScreen._photoAspect,
                  child: PlantPhoto(plant: plant, iconScale: 0.3),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(pad + 2, 14, pad + 2, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MorphReveal(
                begin: 0.2,
                end: 0.5,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        name,
                        style: AppTypography.h1.copyWith(color: cs.onSurface),
                      ),
                    ),
                    if (showLatin) ...[
                      const SizedBox(height: 2),
                      Text(
                        latin,
                        style: AppTypography.body.copyWith(
                          fontSize: 14,
                          fontStyle: FontStyle.italic,
                          color: ext.ink3,
                        ),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.sm),
                    HealthChip(
                      key: const ValueKey('health-chip'),
                      health: plant.health,
                      onTap: () => _setHealth(plant),
                    ),
                  ],
                ),
              ),
              MorphReveal(
                begin: 0.4,
                end: 1,
                slide: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (summary.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        summary,
                        style: AppTypography.body.copyWith(
                          fontSize: 13.5,
                          color: ext.ink2,
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    _Actions(
                      onLog: () => _logWatering(plant),
                      onRescan: () => context.push(
                        '${AppRoutes.camera}?mode=diagnose&plant=${plant.uuid}',
                      ),
                    ),
                    _Section(
                      title: 'Next care',
                      child: _NextCare(plant: plant, now: now),
                    ),
                    if (conditions != null)
                      _Section(
                        title: 'Likes',
                        note: 'Suggested for this species',
                        child: _Likes(conditions: conditions),
                      ),
                    if (plant.healthHistory.isNotEmpty ||
                        plant.pendingRescans.isNotEmpty)
                      _Section(
                        title: 'Health over time',
                        note: 'newest first',
                        child: HealthHistoryStrip(
                          pending: plant.pendingRescans,
                          history: plant.healthHistory,
                          now: now,
                          onOpenScan: (id) =>
                              context.push(scanFullResultPath(id)),
                        ),
                      ),
                    _Section(title: 'Schedule', child: _schedule(plant)),
                    _Section(
                      title: 'About',
                      child: _Card(
                        children: [
                          _EditRow(
                            key: const ValueKey('about-name'),
                            label: 'Name',
                            value: plant.commonName.trim().isEmpty
                                ? null
                                : plant.commonName,
                            placeholder: 'Add a name',
                            onTap: () => _editName(plant),
                          ),
                          _EditRow(
                            key: const ValueKey('about-notes'),
                            label: 'Notes',
                            value: plant.notes.trim().isEmpty
                                ? null
                                : plant.notes,
                            placeholder: 'Add a note',
                            onTap: () => _editNotes(plant),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Center(
                      child: TextButton(
                        onPressed: _removing ? null : () => _remove(plant),
                        style: TextButton.styleFrom(
                          foregroundColor: ext.berry,
                          minimumSize: const Size(44, 48),
                          textStyle: AppTypography.body.copyWith(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        child: const Text('Remove plant'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _schedule(MyPlant plant) {
    final care = plant.care;
    final suggested = care.suggested;
    final water =
        (_waterDraft ?? care.wateringDays ?? suggested?.wateringDays ?? 7)
            .clamp(wateringDaysMin, wateringDaysMax);
    final feedNow = care.fertilizingDays ?? fertilizingDaysOff;
    final feed =
        _feedDraft ??
        (feedNow == fertilizingDaysOff
            ? fertilizingDaysOff
            : feedNow.clamp(fertilizingDaysMin, fertilizingDaysMax));
    final suggestedWater = suggested?.wateringDays;
    final suggestedFeed = suggested?.fertilizingDays;
    return _Card(
      children: [
        _SettingRow(
          icon: LucideIcons.droplet,
          label: 'Water every',
          hint: suggestedWater != null && suggestedWater > 0
              ? 'Suggested $suggestedWater for this species'
              : null,
          trailing: IntervalStepper(
            key: const ValueKey('stepper-water'),
            value: water,
            unset: _waterDraft == null && care.wateringDays == null,
            min: wateringDaysMin,
            max: wateringDaysMax,
            semanticLabel: 'watering interval',
            onChanged: _onWater,
          ),
        ),
        _SettingRow(
          icon: LucideIcons.leaf,
          label: 'Fertilize every',
          hint: suggestedFeed != null && suggestedFeed > 0
              ? 'Suggested $suggestedFeed'
              : null,
          trailing: IntervalStepper(
            key: const ValueKey('stepper-fertilize'),
            value: feed,
            min: fertilizingDaysMin,
            max: fertilizingDaysMax,
            allowZero: true,
            semanticLabel: 'fertilizing interval',
            onChanged: _onFeed,
          ),
        ),
        _SettingRow(
          icon: LucideIcons.bell,
          label: 'Reminders',
          trailing: Switch.adaptive(
            activeTrackColor: Theme.of(context).colorScheme.primary,
            value: care.remindersEnabled,
            onChanged: _setReminders,
          ),
          mergeSemantics: true,
        ),
      ],
    );
  }
}

String _nameOf(MyPlant plant) {
  final name = plant.commonName.trim();
  if (name.isNotEmpty) return name;
  final latin = plant.scientificName.trim();
  return latin.isEmpty ? 'Unnamed plant' : latin;
}

// ------------------------------------------------------------------ parts

/// Back and "···" (which holds Other care tasks and Remove plant), over the
/// page.
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.onBack,
    required this.onRemove,
    required this.onOtherTasks,
  });

  final VoidCallback onBack;
  final VoidCallback? onRemove;

  /// Opens the Garden screen, the only place that adds, completes or skips
  /// task types other than watering and feeding.
  final VoidCallback onOtherTasks;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final style = IconButton.styleFrom(
      backgroundColor: ext.surface2.withValues(alpha: 0.9),
      foregroundColor: cs.onSurface,
      fixedSize: const Size(44, 44),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            style: style,
            onPressed: onBack,
            icon: const Icon(LucideIcons.arrowLeft, size: 20),
          ),
          const Spacer(),
          if (onRemove != null)
            PopupMenuButton<String>(
              tooltip: 'More',
              style: style,
              icon: const Icon(LucideIcons.ellipsis, size: 20),
              onSelected: (value) =>
                  value == 'other-tasks' ? onOtherTasks() : onRemove!(),
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'other-tasks',
                  child: Semantics(
                    label: 'Other care tasks',
                    excludeSemantics: true,
                    child: Row(
                      children: [
                        Icon(
                          LucideIcons.calendarCheck,
                          size: 18,
                          color: cs.onSurface,
                        ),
                        const SizedBox(width: 10),
                        const Text('Other care tasks'),
                      ],
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'remove',
                  child: Row(
                    children: [
                      Icon(LucideIcons.trash2, size: 18, color: ext.berry),
                      const SizedBox(width: 10),
                      Text('Remove plant', style: TextStyle(color: ext.berry)),
                    ],
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Log watering (primary, wider) and Re-scan, side by side.
class _Actions extends StatelessWidget {
  const _Actions({required this.onLog, required this.onRescan});

  final VoidCallback onLog;
  final VoidCallback onRescan;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(15),
    );
    const text = TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 14,
            child: FilledButton.icon(
              onPressed: onLog,
              icon: const Icon(LucideIcons.droplet, size: 18),
              label: const Text('Log watering', textAlign: TextAlign.center),
              style: FilledButton.styleFrom(
                minimumSize: const Size(44, 48),
                shape: shape,
                textStyle: text,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 10,
            child: OutlinedButton.icon(
              onPressed: onRescan,
              icon: const Icon(LucideIcons.scanLine, size: 18),
              label: const Text('Re-scan', textAlign: TextAlign.center),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 48),
                shape: shape,
                textStyle: text,
                foregroundColor: ext.ink2,
                side: BorderSide(color: ext.line2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A titled block of the page, with an optional small note at the end of
/// the title line.
class _Section extends StatelessWidget {
  const _Section({required this.title, this.note, required this.child});

  final String title;
  final String? note;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Padding(
      padding: const EdgeInsets.only(top: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: AppTypography.h3.copyWith(
                      fontSize: 16,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
              if (note != null) ...[
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Text(
                    note!,
                    textAlign: TextAlign.end,
                    style: AppTypography.meta.copyWith(
                      fontSize: 12,
                      color: ext.ink3,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

BoxDecoration _cardDecoration(GreenThumbExtension ext, double radius) =>
    BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: ext.gradCard,
        stops: ext.gradCardStops,
      ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: ext.line),
    );

/// The Water and Fertilize tiles: when each is due, how often, and the
/// last time.
class _NextCare extends StatelessWidget {
  const _NextCare({required this.plant, required this.now});

  final MyPlant plant;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final care = plant.care;
    final water = plant.nextTaskOf('watering');
    final feed = plant.nextTaskOf('fertilizing');
    final feeding = (care.fertilizingDays ?? 0) > 0;
    String every(int? days) => days == null || days <= 0
        ? ''
        : days == 1
        ? 'every day'
        : 'every $days days';
    String meta(int? days, String activity) => [
      every(days),
      if (plant.lastLogOf(activity) case final last?)
        'last ${shortDate(last.logDate)}',
    ].where((s) => s.isNotEmpty).join(' · ');

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _NextTile(
              icon: LucideIcons.droplet,
              label: 'Water',
              value: water == null
                  ? 'Not set'
                  : dueLabel(water.scheduledDate, now),
              late: water != null && daysUntil(water.scheduledDate, now) < 0,
              meta: meta(care.wateringDays, 'watering'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _NextTile(
              icon: LucideIcons.leaf,
              label: 'Fertilize',
              value: !feeding
                  ? 'Off'
                  : feed == null
                  ? 'Not set'
                  : dueLabel(feed.scheduledDate, now),
              late:
                  feeding &&
                  feed != null &&
                  daysUntil(feed.scheduledDate, now) < 0,
              meta: feeding ? meta(care.fertilizingDays, 'fertilizing') : '',
            ),
          ),
        ],
      ),
    );
  }
}

class _NextTile extends StatelessWidget {
  const _NextTile({
    required this.icon,
    required this.label,
    required this.value,
    required this.late,
    required this.meta,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool late;
  final String meta;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: [label, value, if (meta.isNotEmpty) meta].join(', '),
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: _cardDecoration(ext, 18),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 15, color: ext.ink3),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      label,
                      style: AppTypography.meta.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: ext.ink3,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                value,
                style: AppTypography.h3.copyWith(
                  fontSize: 20,
                  color: late ? ext.berry : cs.onSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              if (meta.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  meta,
                  style: AppTypography.meta.copyWith(
                    fontSize: 12,
                    color: ext.ink3,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Light, temperature and humidity the species likes.
class _Likes extends StatelessWidget {
  const _Likes({required this.conditions});

  final Conditions conditions;

  static String _range(int? lo, int? hi, String unit) {
    if (lo == null && hi == null) return '—';
    if (lo == null) return 'up to $hi$unit';
    if (hi == null) return 'from $lo$unit';
    return '$lo–$hi$unit';
  }

  @override
  Widget build(BuildContext context) {
    final c = conditions;
    final light = c.light.trim();
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _Condition(
              icon: LucideIcons.sun,
              label: 'Light',
              value: light.isEmpty ? '—' : light,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _Condition(
              icon: LucideIcons.thermometer,
              label: 'Temp',
              value: _range(c.tempMinC, c.tempMaxC, ' °C'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _Condition(
              icon: LucideIcons.droplets,
              label: 'Humidity',
              value: _range(c.humidityMin, c.humidityMax, ' %'),
            ),
          ),
        ],
      ),
    );
  }
}

class _Condition extends StatelessWidget {
  const _Condition({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Semantics(
      container: true,
      label: '$label: $value',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 11),
        decoration: BoxDecoration(
          color: ext.surface2,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: ext.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 15, color: ext.ink3),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    style: AppTypography.meta.copyWith(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: ext.ink3,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              value,
              style: AppTypography.body.copyWith(
                fontSize: 14,
                height: 1.2,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A rounded card of rows with hairlines between them.
class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return DecoratedBox(
      decoration: _cardDecoration(ext, 18),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) Divider(height: 1, thickness: 1, color: ext.line),
                children[i],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// An icon, a label with an optional hint, and a control at the end. With
/// large text the control moves under the label, so neither is squeezed.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.label,
    this.hint,
    required this.trailing,
    this.mergeSemantics = false,
  });

  final IconData icon;
  final String label;
  final String? hint;
  final Widget trailing;

  /// Reads the label and the control as one node (a switch).
  final bool mergeSemantics;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final stacked = MediaQuery.textScalerOf(context).scale(10) > 13;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AppTypography.body.copyWith(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: cs.onSurface,
          ),
        ),
        if (hint != null)
          Text(
            hint!,
            style: AppTypography.meta.copyWith(fontSize: 12, color: ext.ink3),
          ),
      ],
    );
    final head = Row(
      children: [
        Icon(icon, size: 18, color: ext.ink3),
        const SizedBox(width: 12),
        Expanded(child: text),
        if (!stacked) ...[const SizedBox(width: AppSpacing.sm), trailing],
      ],
    );
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                head,
                const SizedBox(height: AppSpacing.sm),
                Align(alignment: Alignment.centerRight, child: trailing),
              ],
            )
          : ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: head,
            ),
    );
    return mergeSemantics ? MergeSemantics(child: row) : row;
  }
}

/// "Name / Monstera ›": a value of the plant that opens its edit sheet.
class _EditRow extends StatelessWidget {
  const _EditRow({
    super.key,
    required this.label,
    required this.value,
    required this.placeholder,
    required this.onTap,
  });

  final String label;
  final String? value;
  final String placeholder;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final v = value;
    return Semantics(
      button: true,
      label: '$label: ${v ?? 'none'}. Edit',
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: AppTypography.meta.copyWith(
                          fontSize: 12,
                          color: ext.ink3,
                        ),
                      ),
                      Text(
                        v ?? placeholder,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.body.copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: v == null ? ext.ink3 : cs.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Icon(LucideIcons.chevronRight, size: 18, color: ext.ink3),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The page for a plant My Plants does not hold, or could not load.
class _NotHere extends StatelessWidget {
  const _NotHere({
    required this.title,
    required this.body,
    required this.onBack,
  });

  final String title;
  final String body;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    return Align(
      alignment: const Alignment(0, -0.4),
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
                child: Icon(LucideIcons.sprout, size: 40, color: ext.leaf),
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
              const SizedBox(height: AppSpacing.lg),
              FilledButton(
                onPressed: onBack,
                style: FilledButton.styleFrom(minimumSize: const Size(120, 48)),
                child: const Text('Back'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
