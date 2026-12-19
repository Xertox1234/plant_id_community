import 'dart:async';
import 'dart:ui' show lerpDouble;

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
import '../../shared/widgets/api_image.dart';
import '../../services/auth_service.dart';
import '../scan/scan_decisions.dart';
import 'models/my_plant.dart';
import 'my_plants_screen.dart' show MyPlantsSignInPrompt;
import 'providers.dart';
import 'widgets/health_chip_picker.dart';
import 'widgets/health_history_strip.dart';
import 'widgets/plant_grid_card.dart';
import 'widgets/schedule_stepper.dart';

/// The plant page's route: a 300 ms easeOutCubic fade of the body while the
/// photo and the name block fly as Heroes from the grid card. Under reduced
/// motion it is a 150 ms fade and [PlantScreen] turns its Heroes off.
Page<void> plantPage(BuildContext context, GoRouterState state) {
  final reduce = MediaQuery.disableAnimationsOf(context);
  final duration = Duration(milliseconds: reduce ? 150 : 300);
  return CustomTransitionPage<void>(
    key: state.pageKey,
    transitionDuration: duration,
    reverseTransitionDuration: duration,
    child: PlantScreen(uuid: state.pathParameters['uuid'] ?? ''),
    transitionsBuilder: (context, animation, secondaryAnimation, child) =>
        FadeTransition(
          opacity: CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
          child: child,
        ),
  );
}

/// `/my-plants/<x>` where x is not a UUID goes back to the list. Sibling
/// routes such as `/my-plants/care` are declared before `:uuid`, so they
/// never reach this.
String? plantRouteRedirect(BuildContext context, GoRouterState state) =>
    cameraPlantParam(state.pathParameters['uuid']) == null
    ? AppRoutes.myPlants
    : null;

/// The Hero tags shared with [PlantGridCard].
String plantPhotoHeroTag(String uuid) => 'plant-photo-$uuid';
String plantHeadHeroTag(String uuid) => 'plant-head-$uuid';

/// One plant, expanded (mockup frame 2): photo, name and health, the two
/// main actions, what is due, what it likes, its health over time, its
/// schedule and its name and notes. Every change goes through the outbox.
class PlantScreen extends ConsumerStatefulWidget {
  const PlantScreen({super.key, required this.uuid});

  final String uuid;

  static const backKey = Key('plant-back');
  static const menuKey = Key('plant-menu');
  static const topBarBackingKey = Key('plant-top-bar-backing');
  static const healthChipKey = Key('plant-page-health-chip');
  static const removeButtonKey = Key('plant-remove');

  /// The name block's in-flight stand-in during the morph.
  static const headShuttleKey = Key('plant-head-shuttle');

  /// How far a downward drag from the top must travel to close the page.
  static const swipeToClose = 120.0;

  /// How long a stepper waits for more taps before it sends.
  static const scheduleDebounce = Duration(milliseconds: 600);

  @override
  ConsumerState<PlantScreen> createState() => _PlantScreenState();
}

class _PlantScreenState extends ConsumerState<PlantScreen> {
  final _scroll = ScrollController();
  final _name = TextEditingController();
  final _notes = TextEditingController();
  final _nameFocus = FocusNode();
  final _notesFocus = FocusNode();

  /// The last plant shown, so a removal never flashes the "removed" state
  /// while the page leaves.
  MyPlant? _last;
  bool _leaving = false;
  MyPlantsOutbox? _outbox;

  // Stepper values not sent yet; null = show the plant's own.
  int? _water;
  int? _feed;
  Timer? _debounce;

  /// Re-scans kept or dismissed here; hidden until the mirror drops them.
  final _decided = <String>{};

  double? _dragStartY;
  bool _dragClosed = false;

  @override
  void initState() {
    super.initState();
    _nameFocus.addListener(() {
      if (!_nameFocus.hasFocus) _saveName();
    });
    _notesFocus.addListener(() {
      if (!_notesFocus.hasFocus) _saveNotes();
    });
  }

  @override
  void dispose() {
    // A step or an edit left within its debounce or before a blur is still
    // sent (no `ref` here: [_outbox] was captured while mounted).
    _flushSchedule();
    _saveName();
    _saveNotes();
    _debounce?.cancel();
    _scroll.dispose();
    _name.dispose();
    _notes.dispose();
    _nameFocus.dispose();
    _notesFocus.dispose();
    super.dispose();
  }

  // ---- writes ----

  void _failed([String text = "Couldn't save that. Try again."]) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(text)));
  }

  /// Runs an outbox write; a refusal (signed out) shows the SnackBar.
  void _write(Future<void> Function(MyPlantsOutbox o) send) {
    final outbox = _outbox;
    if (outbox == null) return;
    try {
      unawaited(send(outbox).catchError((Object _) => _failed()));
    } catch (_) {
      _failed();
    }
  }

  void _stepWater(int v) {
    setState(() => _water = v);
    _restartDebounce();
  }

  void _stepFeed(int v) {
    setState(() => _feed = v);
    _restartDebounce();
  }

  void _restartDebounce() {
    _debounce?.cancel();
    _debounce = Timer(PlantScreen.scheduleDebounce, () {
      _flushSchedule();
      if (mounted) setState(() {});
    });
  }

  /// Sends one `set_schedule` with only the fields that differ from the
  /// plant (stepping 7 → 8 → 7 sends nothing).
  void _flushSchedule() {
    _debounce?.cancel();
    _debounce = null;
    final plant = _last;
    final water = _water;
    final feed = _feed;
    _water = null;
    _feed = null;
    if (plant == null || _leaving) return;
    final w = water != null && water != plant.care.wateringDays ? water : null;
    final f = feed != null && feed != (plant.care.fertilizingDays ?? 0)
        ? feed
        : null;
    if (w == null && f == null) return;
    _write(
      (o) => o.setSchedule(plant.uuid, wateringDays: w, fertilizingDays: f),
    );
  }

  void _saveName() {
    final plant = _last;
    if (plant == null || _leaving) return;
    final v = _name.text.trim();
    if (v.isEmpty) {
      // Never an empty name: put the current one back.
      _name.text = plant.commonName;
      return;
    }
    if (v == plant.commonName) return;
    _write((o) => o.edit(plant.uuid, commonName: v));
  }

  void _saveNotes() {
    final plant = _last;
    if (plant == null || _leaving) return;
    final v = _notes.text.trim();
    if (v == plant.notes.trim()) return;
    _write((o) => o.edit(plant.uuid, notes: v));
  }

  void _logWatering(MyPlant plant) {
    HapticFeedback.lightImpact();
    _write((o) => o.logCare(plant.uuid, CareType.watering));
  }

  Future<void> _pickHealth(MyPlant plant) async {
    final unset = plant.health.label.trim().isEmpty;
    final picked = await showHealthPicker(
      context,
      current: unset ? null : plant.health.status,
    );
    if (picked == null || !mounted) return;
    if (!unset && picked == plant.health.status) return;
    _write((o) => o.setHealth(plant.uuid, picked));
  }

  void _keepRescan(String scan) {
    HapticFeedback.lightImpact();
    setState(() => _decided.add(scan));
    unawaited(
      ref.read(scanDecisionsProvider).keepScanById(scan).catchError((Object _) {
        if (mounted) setState(() => _decided.remove(scan));
        _failed();
      }),
    );
  }

  Future<void> _dismissRescan(String scan) async {
    setState(() => _decided.add(scan));
    try {
      await ref.read(scanDecisionsProvider).dismiss(scan);
    } catch (_) {
      if (mounted) setState(() => _decided.remove(scan));
      _failed("Couldn't dismiss that scan. Try again.");
    }
  }

  Future<void> _confirmRemove(MyPlant plant) async {
    final name = plant.commonName.isEmpty
        ? plant.scientificName
        : plant.commonName;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove $name?'),
        content: const Text(
          'Its care history goes, and its scan photos are erased too. '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    HapticFeedback.mediumImpact();
    final decisions = ref.read(scanDecisionsProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    _debounce?.cancel();
    setState(() => _leaving = true);
    GoRouter.of(context).go(AppRoutes.myPlants);
    try {
      await decisions.removePlant(plant);
    } catch (_) {
      messenger?.showSnackBar(
        const SnackBar(content: Text("Couldn't remove that plant. Try again.")),
      );
    }
  }

  void _close() {
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    if (router.canPop()) {
      router.pop();
    } else {
      router.go(AppRoutes.myPlants);
    }
  }

  // ---- swipe down to close ----

  void _onPointerDown(PointerDownEvent e) {
    _dragClosed = false;
    final atTop = !_scroll.hasClients || _scroll.offset <= 0;
    _dragStartY = atTop ? e.position.dy : null;
  }

  void _onPointerMove(PointerMoveEvent e) {
    final start = _dragStartY;
    if (start == null || _dragClosed) return;
    if (_scroll.hasClients && _scroll.offset > 0) {
      _dragStartY = null;
      return;
    }
    if (e.position.dy - start >= PlantScreen.swipeToClose) {
      _dragClosed = true;
      _close();
    }
  }

  // ---- build ----

  @override
  Widget build(BuildContext context) {
    _outbox = ref.watch(myPlantsOutboxProvider);
    final uid = ref.watch(currentUserIdProvider);
    if (uid == null || uid.isEmpty) {
      return const Scaffold(body: SafeArea(child: MyPlantsSignInPrompt()));
    }
    final view = ref.watch(myPlantsProvider);
    final live = ref.watch(myPlantProvider(widget.uuid));
    if (live != null && !_leaving) _last = live;
    final plant = _leaving ? _last : live;
    final reduce = MediaQuery.disableAnimationsOf(context);

    if (plant == null) {
      return Scaffold(
        body: view.hasValue || view.hasError
            ? const _RemovedState()
            : const Center(child: CircularProgressIndicator()),
      );
    }
    _syncAbout(plant);

    return HeroMode(
      enabled: !reduce,
      child: Scaffold(
        body: Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: (_) => _dragStartY = null,
          child: Stack(
            children: [
              _content(context, plant),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ListenableBuilder(
                  listenable: _scroll,
                  builder: (context, _) => _TopBar(
                    scrolled:
                        _scroll.hasClients &&
                        _scroll.offset > _TopBar.backingAfter,
                    reduceMotion: reduce,
                    onBack: _close,
                    onRemove: () => _confirmRemove(plant),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Keeps the About fields on the plant's values unless one is being edited.
  void _syncAbout(MyPlant plant) {
    if (!_nameFocus.hasFocus && _name.text != plant.commonName) {
      _name.text = plant.commonName;
    }
    if (!_notesFocus.hasFocus && _notes.text != plant.notes) {
      _notes.text = plant.notes;
    }
  }

  Widget _content(BuildContext context, MyPlant plant) {
    final ext = context.canopy;
    final today = ref.watch(myPlantsTodayProvider);
    final kept = ref.watch(pendingKeptScansProvider);
    final pending = [
      for (final r in plant.pendingRescans)
        if (!kept.contains(r.scanUuid) && !_decided.contains(r.scanUuid)) r,
    ];
    final water = plant.nextTasks
        .where((t) => t.type == CareType.watering)
        .firstOrNull;
    // Also a plant with no watering schedule: its logged watering has no
    // task to mark, only the pending care entry.
    final watered =
        (water?.awaitingServer ?? false) ||
        plant.recentCare.any(
          (c) => c.pending && c.activity == CareType.watering.name,
        );
    final source = healthSourceText(plant.health);
    final summary = plant.health.summary.trim();
    final top = MediaQuery.paddingOf(context).top;

    return ListView(
      controller: _scroll,
      padding: EdgeInsets.only(
        top: top + _TopBar.height,
        bottom: MediaQuery.paddingOf(context).bottom + AppSpacing.xl2,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
          child: AspectRatio(
            aspectRatio: 4 / 3.3,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_photoRadius),
                boxShadow: ext.shadow1,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(_photoRadius),
                child: Hero(
                  tag: plantPhotoHeroTag(plant.uuid),
                  flightShuttleBuilder: _photoShuttle,
                  child: _photo(context, plant),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Hero(
                tag: plantHeadHeroTag(plant.uuid),
                flightShuttleBuilder: _headShuttle,
                child: Material(
                  type: MaterialType.transparency,
                  child: _head(context, plant),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppSpacing.sm,
                children: [
                  _PressScale(
                    child: HealthChip(
                      key: PlantScreen.healthChipKey,
                      health: plant.health,
                      onTap: () => _pickHealth(plant),
                    ),
                  ),
                  if (source != null)
                    Text(
                      source,
                      style: AppTypography.meta.copyWith(
                        fontSize: 13,
                        color: ext.ink3,
                      ),
                    ),
                ],
              ),
              if (summary.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  summary,
                  style: AppTypography.bodySm.copyWith(
                    fontSize: 13.5,
                    color: ext.ink2,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 14,
                    child: _PressScale(
                      child: FilledButton.icon(
                        onPressed: watered ? null : () => _logWatering(plant),
                        style: _actionStyle(),
                        icon: Icon(
                          watered ? LucideIcons.check : LucideIcons.droplet,
                          size: 18,
                        ),
                        label: Text(watered ? 'Watered' : 'Log watering'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 10,
                    child: _PressScale(
                      child: OutlinedButton.icon(
                        onPressed: () => GoRouter.maybeOf(
                          context,
                        )?.push(cameraRescanPath(plant.uuid)),
                        style: _actionStyle().copyWith(
                          foregroundColor: WidgetStatePropertyAll(ext.ink2),
                          side: WidgetStatePropertyAll(
                            BorderSide(color: ext.line2),
                          ),
                        ),
                        icon: const Icon(LucideIcons.scan, size: 18),
                        label: const Text('Re-scan'),
                      ),
                    ),
                  ),
                ],
              ),
              _Section(
                title: 'Next care',
                child: _NextCare(plant: plant, today: today),
              ),
              if (plant.conditions case final c?)
                _Section(
                  title: 'Likes',
                  note: plant.scientificName.isEmpty
                      ? null
                      : 'for ${plant.scientificName}',
                  child: _Likes(conditions: c),
                ),
              if (pending.isNotEmpty || plant.healthHistory.isNotEmpty)
                _Section(
                  title: 'Health over time',
                  note: 'newest first',
                  child: HealthHistoryStrip(
                    pending: pending,
                    history: plant.healthHistory,
                    today: today,
                    onKeep: _keepRescan,
                    onDismiss: _dismissRescan,
                  ),
                ),
              _Section(title: 'Schedule', child: _schedule(context, plant)),
              _Section(title: 'About', child: _about(context, plant)),
              Center(
                child: TextButton(
                  key: PlantScreen.removeButtonKey,
                  onPressed: () => _confirmRemove(plant),
                  style: TextButton.styleFrom(
                    foregroundColor: ext.berry,
                    minimumSize: const Size(44, 48),
                    textStyle: AppTypography.uiLabel.copyWith(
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
    );
  }

  static const _photoRadius = 26.0;

  ButtonStyle _actionStyle() => ButtonStyle(
    minimumSize: const WidgetStatePropertyAll(Size.fromHeight(48)),
    padding: const WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    ),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
    ),
    textStyle: WidgetStatePropertyAll(
      AppTypography.uiLabel.copyWith(
        fontSize: 14.5,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _photo(BuildContext context, MyPlant plant) {
    final url = plant.photoUrl;
    if (url == null) return PlantAccentTile(uuid: plant.uuid);
    return ApiImage(
      url: url,
      fit: BoxFit.cover,
      placeholder: (_, _) => photoPlaceholder(context),
      errorWidget: (_, _, _) => photoPlaceholder(context),
    );
  }

  Widget _head(BuildContext context, MyPlant plant) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final latin = plant.scientificName.trim();
    final name = plant.commonName.isEmpty ? latin : plant.commonName;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          name,
          style: AppTypography.h1.copyWith(
            height: 1.08,
            letterSpacing: 28 * -0.02,
            color: cs.onSurface,
          ),
        ),
        if (latin.isNotEmpty && plant.commonName.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            latin,
            style: AppTypography.bodySm.copyWith(
              fontSize: 14,
              fontStyle: FontStyle.italic,
              color: ext.ink3,
            ),
          ),
        ],
      ],
    );
  }

  Widget _schedule(BuildContext context, MyPlant plant) {
    final care = plant.care;
    final water = _water ?? care.wateringDays;
    final feed = _feed ?? care.fertilizingDays ?? 0;
    return _Group(
      children: [
        _Row(
          icon: LucideIcons.droplet,
          label: 'Water every',
          hint: care.suggestedWatering == null
              ? null
              : 'Suggested ${care.suggestedWatering} for this species',
          trailing: ScheduleStepper(
            keyPrefix: 'water',
            label: 'Water every',
            value: water,
            start: care.suggestedWatering ?? 7,
            min: 1,
            max: 60,
            onChanged: _stepWater,
          ),
        ),
        _Row(
          icon: LucideIcons.leaf,
          label: 'Fertilize every',
          hint: care.suggestedFertilizing == null
              ? null
              : 'Suggested ${care.suggestedFertilizing} for this species',
          trailing: ScheduleStepper(
            keyPrefix: 'fertilize',
            label: 'Fertilize every',
            value: feed,
            start: 0,
            min: 0,
            max: 365,
            onChanged: _stepFeed,
          ),
        ),
        _Row(
          icon: LucideIcons.bell,
          label: 'Reminders',
          trailing: Switch(
            value: care.remindersEnabled,
            onChanged: (on) {
              HapticFeedback.selectionClick();
              _write((o) => o.setSchedule(plant.uuid, remindersEnabled: on));
            },
          ),
        ),
      ],
    );
  }

  Widget _about(BuildContext context, MyPlant plant) {
    final ext = context.canopy;
    InputDecoration deco(String? hint) => InputDecoration(
      isDense: true,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      filled: false,
      contentPadding: const EdgeInsets.symmetric(vertical: 8),
      hintText: hint,
      hintStyle: TextStyle(color: ext.ink3),
    );
    Widget field({
      required String label,
      required Key key,
      required TextEditingController controller,
      required FocusNode focus,
      String? hint,
      bool multiline = false,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AppTypography.meta.copyWith(fontSize: 12, color: ext.ink3),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: TextField(
              key: key,
              controller: controller,
              focusNode: focus,
              decoration: deco(hint),
              minLines: 1,
              maxLines: multiline ? 5 : 1,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: multiline
                  ? TextInputAction.newline
                  : TextInputAction.done,
              onSubmitted: multiline ? null : (_) => focus.unfocus(),
              onTapOutside: (_) => focus.unfocus(),
              style: AppTypography.body.copyWith(
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
    return _Group(
      children: [
        field(
          label: 'Name',
          key: const ValueKey('about-name'),
          controller: _name,
          focus: _nameFocus,
        ),
        field(
          label: 'Notes',
          key: const ValueKey('about-notes'),
          controller: _notes,
          focus: _notesFocus,
          hint: 'Add a note',
          multiline: true,
        ),
      ],
    );
  }
}

/// The photo in flight: its corners go from the card's to the page's.
/// The animation reads 0 on the grid and 1 on the page in both directions.
Widget _photoShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final page = direction == HeroFlightDirection.push
      ? toHeroContext
      : fromHeroContext;
  final child = (page.widget as Hero).child;
  return AnimatedBuilder(
    animation: animation,
    builder: (context, _) => ClipRRect(
      borderRadius: BorderRadius.circular(
        lerpDouble(
          AppSpacing.rMd,
          _PlantScreenState._photoRadius,
          animation.value,
        )!,
      ),
      child: child,
    ),
  );
}

/// The name block in flight: the card's and the page's blocks, each laid
/// out at its own size (so neither can overflow) and scaled into the flight
/// rectangle, cross-fading as they go.
Widget _headShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final push = direction == HeroFlightDirection.push;
  final card = push ? fromHeroContext : toHeroContext;
  final page = push ? toHeroContext : fromHeroContext;

  Widget layer(BuildContext heroContext) {
    final box = heroContext.findRenderObject();
    final size = box is RenderBox && box.hasSize ? box.size : null;
    if (size == null || size.isEmpty) return const SizedBox.shrink();
    return FittedBox(
      fit: BoxFit.contain,
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(
        size: size,
        child: (heroContext.widget as Hero).child,
      ),
    );
  }

  return Material(
    key: PlantScreen.headShuttleKey,
    type: MaterialType.transparency,
    child: Stack(
      fit: StackFit.expand,
      children: [
        FadeTransition(
          opacity: ReverseAnimation(animation),
          child: layer(card),
        ),
        FadeTransition(opacity: animation, child: layer(page)),
      ],
    ),
  );
}

/// A press that scales the control to 0.97 over 100 ms; under reduced
/// motion it dims instead. Listens to raw pointers, so it never competes
/// with the control's own tap.
class _PressScale extends StatefulWidget {
  const _PressScale({required this.child});

  final Widget child;

  @override
  State<_PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<_PressScale> {
  bool _down = false;

  void _set(bool down) {
    if (_down != down) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    const d = Duration(milliseconds: 100);
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: reduce
          ? AnimatedOpacity(
              opacity: _down ? 0.8 : 1,
              duration: d,
              child: widget.child,
            )
          : AnimatedScale(
              scale: _down ? 0.97 : 1,
              duration: d,
              curve: Curves.easeOut,
              child: widget.child,
            ),
    );
  }
}

/// Back and "···" over the top of the page; both 44 pt round buttons.
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.scrolled,
    required this.reduceMotion,
    required this.onBack,
    required this.onRemove,
  });

  /// True once content has scrolled under the bar: the backing shows.
  final bool scrolled;
  final bool reduceMotion;
  final VoidCallback onBack;
  final VoidCallback onRemove;

  static const height = 52.0;

  /// Scroll offset after which the backing fades in.
  static const backingAfter = 8.0;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    final round = BoxDecoration(
      shape: BoxShape.circle,
      color: ext.surface2.withValues(alpha: 0.9),
      boxShadow: ext.shadow1,
    );
    // Opaque to hits over its whole area (status bar included), so a tap
    // here never reaches the content scrolled underneath.
    return Listener(
      behavior: HitTestBehavior.opaque,
      child: Stack(
        children: [
          Positioned.fill(
            child: AnimatedOpacity(
              opacity: scrolled ? 1 : 0,
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 150),
              child: DecoratedBox(
                key: PlantScreen.topBarBackingKey,
                decoration: BoxDecoration(
                  color: ext.ground,
                  border: Border(bottom: BorderSide(color: ext.line)),
                ),
              ),
            ),
          ),
          _controls(context, round, ext, cs),
        ],
      ),
    );
  }

  Widget _controls(
    BuildContext context,
    BoxDecoration round,
    GreenThumbExtension ext,
    ColorScheme cs,
  ) {
    return SafeArea(
      bottom: false,
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              DecoratedBox(
                decoration: round,
                child: IconButton(
                  key: PlantScreen.backKey,
                  tooltip: 'Back',
                  onPressed: onBack,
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
              DecoratedBox(
                decoration: round,
                child: PopupMenuButton<String>(
                  key: PlantScreen.menuKey,
                  tooltip: 'More',
                  constraints: const BoxConstraints(minWidth: 180),
                  onSelected: (v) {
                    if (v == 'remove') onRemove();
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'remove',
                      child: Row(
                        children: [
                          Icon(LucideIcons.trash2, size: 18, color: ext.berry),
                          const SizedBox(width: AppSpacing.sm),
                          Text(
                            'Remove plant',
                            style: TextStyle(color: ext.berry),
                          ),
                        ],
                      ),
                    ),
                  ],
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Icon(
                      LucideIcons.ellipsis,
                      size: 22,
                      color: cs.onSurface,
                    ),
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

/// "This plant was removed": a plant no longer (or not yet) in the mirror.
class _RemovedState extends StatelessWidget {
  const _RemovedState();

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.sprout, size: 40, color: ext.ink3),
              const SizedBox(height: AppSpacing.md),
              Text(
                'This plant was removed',
                textAlign: TextAlign.center,
                style: AppTypography.h3,
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'It may have been removed on another device.',
                textAlign: TextAlign.center,
                style: AppTypography.bodySm.copyWith(color: ext.ink2),
              ),
              const SizedBox(height: AppSpacing.lg),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(44, 48)),
                onPressed: () =>
                    GoRouter.maybeOf(context)?.go(AppRoutes.myPlants),
                child: const Text('Back to My Plants'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A titled block of the page, 22 pt below the one before.
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.note});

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
              Flexible(
                flex: 3,
                child: Text(
                  title,
                  style: AppTypography.h3.copyWith(
                    fontSize: 16,
                    letterSpacing: 16 * -0.01,
                  ),
                ),
              ),
              if (note != null) ...[
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  flex: 2,
                  child: Text(
                    note!,
                    textAlign: TextAlign.end,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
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

/// A card holding rows split by hairlines (Schedule, About).
class _Group extends StatelessWidget {
  const _Group({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ext.line),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: ext.gradCard,
          stops: ext.gradCardStops,
        ),
      ),
      child: Column(
        children: [
          for (final (i, c) in children.indexed) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: ext.line),
            c,
          ],
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.label,
    required this.trailing,
    this.hint,
  });

  final IconData icon;
  final String label;
  final String? hint;
  final Widget trailing;

  /// The label block wants at least this much beside the control; with
  /// less (a narrow phone, large text) the control drops below it.
  static const _minLabel = 120.0;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          this.label,
          style: AppTypography.uiLabel.copyWith(
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (hint != null)
          Text(
            hint!,
            style: AppTypography.meta.copyWith(fontSize: 12, color: ext.ink3),
          ),
      ],
    );
    final head = [
      Icon(icon, size: 18, color: ext.ink2),
      const SizedBox(width: 12),
      Expanded(child: label),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
      child: LayoutBuilder(
        builder: (context, box) {
          final scaler = MediaQuery.textScalerOf(context);
          // The stepper: two 44 pt buttons and a value about 5 em wide.
          final control = 88 + scaler.scale(14) * 5 + 12;
          if (box.maxWidth - 30 - control >= _minLabel) {
            return Row(
              children: [
                ...head,
                const SizedBox(width: AppSpacing.sm),
                trailing,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: head),
              const SizedBox(height: 6),
              Align(alignment: Alignment.centerRight, child: trailing),
            ],
          );
        },
      ),
    );
  }
}

/// "Next care": water and fertilize side by side.
class _NextCare extends StatelessWidget {
  const _NextCare({required this.plant, required this.today});

  final MyPlant plant;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final care = plant.care;
    NextTask? task(CareType t) =>
        plant.nextTasks.where((x) => x.type == t).firstOrNull;
    final water = task(CareType.watering);
    final feed = task(CareType.fertilizing);
    final lastWater = plant.recentCare
        .where((c) => c.activity == CareType.watering.name && c.at != null)
        .map((c) => c.at!)
        .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);

    String every(int? days) => days == null
        ? ''
        : days == 1
        ? 'every day'
        : 'every $days days';

    final waterMeta = [
      every(care.wateringDays),
      if (lastWater != null)
        'last ${DateFormat('MMM d').format(lastWater.toLocal())}',
    ].where((s) => s.isNotEmpty).join(' · ');

    final feedOff = care.fertilizingDays == null;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _NextCard(
              icon: LucideIcons.droplet,
              label: 'Water',
              value: water == null
                  ? (text: 'Not set', late: false)
                  : water.awaitingServer
                  ? (text: 'Done, updating', late: false)
                  : _due(water.due, today),
              meta: waterMeta,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _NextCard(
              icon: LucideIcons.leaf,
              label: 'Fertilize',
              value: feedOff
                  ? (text: 'Off', late: false)
                  : feed == null
                  ? (text: 'Not set', late: false)
                  : feed.awaitingServer
                  ? (text: 'Done, updating', late: false)
                  : _due(feed.due, today),
              meta: feedOff ? '' : every(care.fertilizingDays),
            ),
          ),
        ],
      ),
    );
  }

  static ({String text, bool late}) _due(DateTime due, DateTime today) {
    final days = dayOffset(due, today);
    if (days == 0) return (text: 'Today', late: false);
    if (days < 0) {
      return (text: '${-days} ${days == -1 ? "day" : "days"} late', late: true);
    }
    return (text: 'In $days ${days == 1 ? "day" : "days"}', late: false);
  }
}

class _NextCard extends StatelessWidget {
  const _NextCard({
    required this.icon,
    required this.label,
    required this.value,
    required this.meta,
  });

  final IconData icon;
  final String label;
  final ({String text, bool late}) value;
  final String meta;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ext.line),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: ext.gradCard,
          stops: ext.gradCardStops,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: ext.ink3),
              const SizedBox(width: 6),
              Flexible(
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
            value.text,
            style: AppTypography.h3.copyWith(
              fontSize: 20,
              letterSpacing: 20 * -0.01,
              color: value.late ? ext.berry : cs.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              meta,
              style: AppTypography.meta.copyWith(fontSize: 12, color: ext.ink3),
            ),
          ],
        ],
      ),
    );
  }
}

/// "Likes": light, temperature and humidity, each only when known.
class _Likes extends StatelessWidget {
  const _Likes({required this.conditions});

  final Conditions conditions;

  static String? _range(int? lo, int? hi, String unit) {
    if (lo != null && hi != null) return '$lo–$hi $unit';
    if (lo != null) return 'from $lo $unit';
    if (hi != null) return 'up to $hi $unit';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = conditions;
    final cells = <(IconData, String, String)>[
      if (c.light.trim().isNotEmpty) (LucideIcons.sun, 'Light', c.light.trim()),
      if (_range(c.tempMinC, c.tempMaxC, '°C') case final t?)
        (LucideIcons.thermometer, 'Temp', t),
      if (_range(c.humidityMin, c.humidityMax, '%') case final h?)
        (LucideIcons.droplets, 'Humidity', h),
    ];
    if (cells.isEmpty) return const SizedBox.shrink();
    final ext = context.canopy;
    final cs = Theme.of(context).colorScheme;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, (icon, label, value)) in cells.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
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
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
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
                      style: AppTypography.uiLabel.copyWith(
                        fontSize: 14,
                        height: 1.2,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
