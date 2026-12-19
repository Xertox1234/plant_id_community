import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../data/my_plants_view.dart';
import '../models/my_plant.dart';
import '../screens/plant_screen.dart';
import 'plant_tile.dart';

part 'card_morph_page.g.dart';

/// Where a My Plants tile sat when it was tapped: the route `extra` of
/// `/my-plants/:uuid` that the card morph starts from. Both rects are in
/// global coordinates.
@immutable
class MorphOrigin {
  const MorphOrigin({
    required this.card,
    required this.photo,
    required this.uuid,
  });

  /// The whole tile.
  final Rect card;

  /// The tile's photo.
  final Rect photo;

  final String uuid;
}

/// One card in flight: its plant and the page flying it.
@immutable
class MorphFlight {
  const MorphFlight(this.uuid, this.owner);

  final String uuid;

  /// The flight's page; only it can end the flight.
  final Object owner;
}

/// The card flying (or being dragged) between its tile and the expanded
/// page, or null. Its tile paints only its empty slot meanwhile, so the
/// plant never shows twice.
@Riverpod(keepAlive: true)
class MorphInFlight extends _$MorphInFlight {
  @override
  MorphFlight? build() => null;

  void start(String uuid, Object owner) {
    if (!ref.mounted) return;
    if (state?.uuid == uuid && identical(state?.owner, owner)) return;
    state = MorphFlight(uuid, owner);
  }

  /// Ends [owner]'s flight, and only that: a newer flight of the same plant
  /// (it was opened again while flying home) is left alone.
  void end(Object owner) {
    // A deferred end can land after the app's providers are torn down.
    if (!ref.mounted) return;
    if (identical(state?.owner, owner)) state = null;
  }
}

/// The card morph's progress, 0 on the tile and 1 on the full page. Absent
/// (read as 1) when the page did not morph in.
class MorphProgress extends InheritedWidget {
  const MorphProgress({super.key, required this.t, required super.child});

  final double t;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MorphProgress>()?.t ?? 1;

  /// Whether the page is drawn on a morph card, without depending on [t].
  static bool isPresent(BuildContext context) =>
      context.getInheritedWidgetOfExactType<MorphProgress>() != null;

  @override
  bool updateShouldNotify(MorphProgress oldWidget) => oldWidget.t != t;
}

/// Fades [child] in over [MorphProgress.t] from [begin] to [end], and with
/// [slide] lifts it into place too.
class MorphReveal extends StatelessWidget {
  const MorphReveal({
    super.key,
    required this.begin,
    required this.end,
    this.slide = false,
    required this.child,
  });

  final double begin, end;
  final bool slide;
  final Widget child;

  /// How far a sliding block rises into place.
  static const _rise = 16.0;

  @override
  Widget build(BuildContext context) {
    final t = MorphProgress.of(context);
    if (t >= 1) return _wrap(1, child);
    final v = Interval(begin, end, curve: Curves.easeOut).transform(t);
    return _wrap(v, child);
  }

  // One shape at every t, so the child keeps its state when the morph ends.
  Widget _wrap(double v, Widget child) => Opacity(
    opacity: v,
    child: Transform.translate(
      offset: Offset(0, slide ? (1 - v) * _rise : 0),
      child: child,
    ),
  );
}

/// Keeps [child]'s space but paints nothing while the card is morphing: the
/// flying photo stands in for it.
class MorphHidden extends StatelessWidget {
  const MorphHidden({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Visibility.maintain(
    visible: MorphProgress.of(context) >= 1,
    child: child,
  );
}

// ------------------------------------------------------------- swipe down

/// What swipe-down-to-close moves: the page's card.
abstract interface class SwipeDownTarget {
  /// Whether the page can be closed by a swipe (something is under it and
  /// it is not mid-transition).
  bool get enabled;

  /// How far the card is pulled down, in logical pixels.
  double get offset;

  void dragBy(double dy);

  /// The finger left with [downVelocity] px/s (positive is down).
  void release(double downVelocity);

  /// The page's scroll view, so the photo flies home from where it is.
  void trackScroll(ScrollController controller);
}

/// Hands the [SwipeDownTarget] to the page's scroll view.
class SwipeDownScope extends InheritedWidget {
  const SwipeDownScope({super.key, required this.target, required super.child});

  final SwipeDownTarget target;

  static SwipeDownTarget? find(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SwipeDownScope>()?.target;

  @override
  bool updateShouldNotify(SwipeDownScope oldWidget) =>
      oldWidget.target != target;
}

/// A scroll controller whose drags, while the list is at its top, pull the
/// card down instead of overscrolling. A drag back up gives the pull back
/// before the list scrolls again.
class SwipeDownScrollController extends ScrollController {
  SwipeDownScrollController({required this.target});

  /// Looked up on each drag: the page may not be on a morph card.
  final SwipeDownTarget? Function() target;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _SwipeDownScrollPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
    target: target,
  );
}

class _SwipeDownScrollPosition extends ScrollPositionWithSingleContext {
  _SwipeDownScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
    required this.target,
  });

  final SwipeDownTarget? Function() target;

  @override
  void applyUserOffset(double delta) {
    final t = target();
    if (t == null || !t.enabled) return super.applyUserOffset(delta);
    final pulled = t.offset > 0;
    if (!pulled && !(delta > 0 && pixels <= minScrollExtent)) {
      return super.applyUserOffset(delta);
    }
    final next = t.offset + delta;
    if (next >= 0) {
      t.dragBy(delta);
    } else {
      // Pulled all the way back: the rest scrolls the list.
      t.dragBy(-t.offset);
      super.applyUserOffset(next);
    }
  }

  @override
  void goBallistic(double velocity) {
    final t = target();
    if (t != null && t.offset > 0) {
      // The scroll's velocity is in pixels; a downward fling is negative.
      t.release(-velocity);
      return super.goBallistic(0);
    }
    super.goBallistic(velocity);
  }
}

// ------------------------------------------------------------------- page

/// `/my-plants/:uuid`: the expanded plant card, morphing out of the tile
/// that was tapped (a container transform done in the page transition: the
/// tile lives in the tab's navigator and this page on the root one, so a
/// `Hero` cannot fly between them).
///
/// With an [origin] it paints a dimming backdrop, the card surface growing
/// from the tile to the screen with the page drawn on it, and the plant's
/// photo flying from the tile's photo to the page's. Without one (a deep
/// link, a push, a reminder) or with reduced motion it fades in.
///
/// The page can be swiped down to close while it is scrolled to the top.
class CardMorphPage<T> extends CustomTransitionPage<T> {
  CardMorphPage({
    required LocalKey super.key,
    required super.child,
    this.origin,
  }) : super(
         // The tab stays painted under the card, for the morph and the drag.
         opaque: false,
         transitionDuration: origin == null ? fadeDuration : forwardDuration,
         reverseTransitionDuration: origin == null
             ? fadeDuration
             : reverseDuration,
         transitionsBuilder: (context, animation, secondary, child) =>
             _CardMorph(animation: animation, origin: origin, child: child),
       );

  final MorphOrigin? origin;

  static const forwardDuration = Duration(milliseconds: 380);
  static const reverseDuration = Duration(milliseconds: 300);
  static const fadeDuration = Duration(milliseconds: 150);

  /// A pull past this closes the page...
  static const closeDistance = 120.0;

  /// ...and so does a downward fling this fast (px/s).
  static const closeVelocity = 700.0;

  /// The card (its clip), and the photo in flight.
  static const cardKey = ValueKey('morph-card');
  static const flyingPhotoKey = ValueKey('morph-flying-photo');

  /// The page for [state], morphing from its `extra` when that is a
  /// [MorphOrigin] and motion is not reduced.
  static CardMorphPage<void> forRoute(
    BuildContext context,
    GoRouterState state,
    Widget child,
  ) {
    final extra = state.extra;
    final origin =
        extra is MorphOrigin && !MediaQuery.disableAnimationsOf(context)
        ? extra
        : null;
    return CardMorphPage<void>(
      key: state.pageKey,
      origin: origin,
      child: child,
    );
  }
}

class _CardMorph extends ConsumerStatefulWidget {
  const _CardMorph({
    required this.animation,
    required this.origin,
    required this.child,
  });

  final Animation<double> animation;
  final MorphOrigin? origin;
  final Widget child;

  @override
  ConsumerState<_CardMorph> createState() => _CardMorphState();
}

class _CardMorphState extends ConsumerState<_CardMorph>
    with SingleTickerProviderStateMixin
    implements SwipeDownTarget {
  /// Keeps the page's state if the layers around it change shape.
  final _pageKey = GlobalKey(debugLabel: 'morph page');

  /// The pull-down distance; also runs the spring back.
  late final AnimationController _drag = AnimationController.unbounded(
    vsync: this,
  );
  late CurvedAnimation _curve;
  late final MorphInFlight _inFlight;
  bool _closing = false;
  ScrollController? _pageScroll;

  @override
  void initState() {
    super.initState();
    _inFlight = ref.read(morphInFlightProvider.notifier);
    _curve = _curved(widget.animation);
    widget.animation.addStatusListener(_onStatus);
    // Building: the provider is set just after this frame, which the card,
    // drawn over the tile, already covers.
    if (widget.animation.status.isAnimating) _onStatus(widget.animation.status);
  }

  CurvedAnimation _curved(Animation<double> a) => CurvedAnimation(
    parent: a,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didUpdateWidget(_CardMorph old) {
    super.didUpdateWidget(old);
    if (old.animation != widget.animation) {
      old.animation.removeStatusListener(_onStatus);
      widget.animation.addStatusListener(_onStatus);
      _curve.dispose();
      _curve = _curved(widget.animation);
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatus);
    _curve.dispose();
    _drag.dispose();
    if (widget.origin != null) scheduleMicrotask(() => _inFlight.end(this));
    super.dispose();
  }

  void _onStatus(AnimationStatus status) {
    _setInFlight(status.isAnimating || _drag.value > 0);
  }

  void _setInFlight(bool on) {
    final uuid = widget.origin?.uuid;
    if (uuid == null) return;
    void apply() => on ? _inFlight.start(uuid, this) : _inFlight.end(this);
    // A declarative pop runs inside the navigator's build, where providers
    // cannot change; the card covers the tile at that moment anyway.
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks || !mounted) {
      scheduleMicrotask(apply);
    } else {
      apply();
    }
  }

  // ------------------------------------------------------ SwipeDownTarget

  @override
  bool get enabled =>
      !_closing &&
      widget.animation.status == AnimationStatus.completed &&
      (ModalRoute.of(context)?.isCurrent ?? false) &&
      Navigator.of(context).canPop();

  @override
  double get offset => math.max(0, _drag.value);

  @override
  void trackScroll(ScrollController controller) => _pageScroll = controller;

  /// How far the page is scrolled down (0 at the top or when unknown).
  double get _scrolled {
    final scroll = _pageScroll;
    if (scroll == null || !scroll.hasClients) return 0;
    return math.max(0, scroll.positions.first.pixels);
  }

  @override
  void dragBy(double dy) {
    if (_drag.isAnimating) _drag.stop();
    final was = offset;
    _drag.value = math.max(0, offset + dy);
    if (was == 0 && offset > 0) _setInFlight(true);
  }

  @override
  void release(double downVelocity) {
    if (offset >= CardMorphPage.closeDistance ||
        downVelocity >= CardMorphPage.closeVelocity) {
      _closing = true;
      // The card flies home from where the finger left it.
      unawaited(
        Navigator.of(context).maybePop().then((popped) {
          if (popped || !mounted) return;
          // Refused (a PopScope): back to full screen.
          _closing = false;
          _springBack(0);
        }),
      );
      return;
    }
    _springBack(downVelocity);
  }

  void _springBack(double velocity) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _drag.value = 0;
      _setInFlight(false);
      return;
    }
    // Critically damped, carrying the finger's velocity: no bounce.
    final spring = SpringDescription.withDampingRatio(
      mass: 1,
      stiffness: 420,
      ratio: 1,
    );
    _drag
        .animateWith(SpringSimulation(spring, offset, 0, velocity))
        .whenComplete(() {
          if (!mounted) return;
          _drag.value = 0;
          if (!widget.animation.status.isAnimating) _setInFlight(false);
        });
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final uuid = widget.origin?.uuid;
    final plant = uuid == null
        ? null
        : ref.watch(myPlantsViewProvider.select((v) => v.plantById(uuid)));
    final page = SwipeDownScope(
      target: this,
      child: KeyedSubtree(key: _pageKey, child: widget.child),
    );
    return AnimatedBuilder(
      animation: Listenable.merge([widget.animation, _drag]),
      // The route's own box, not the window: the two match in the app.
      builder: (context, _) => LayoutBuilder(
        builder: (context, box) => _layers(context, box.biggest, page, plant),
      ),
    );
  }

  Widget _layers(BuildContext context, Size size, Widget page, MyPlant? plant) {
    final theme = Theme.of(context);
    final ext = context.canopy;
    final origin = widget.origin;
    final morph = origin != null && !MediaQuery.disableAnimationsOf(context);

    // The pulled-down card: shifted by the pull, a little smaller, rounder.
    final d = offset;
    final pull = (d / size.height).clamp(0.0, 1.0);
    final dragScale = 1 - 0.2 * pull;
    final dragged = Rect.fromLTWH(
      size.width * (1 - dragScale) / 2,
      d,
      size.width * dragScale,
      size.height * dragScale,
    );
    final dragRadius = AppSpacing.rLg * (d / 48).clamp(0.0, 1.0);

    final double t;
    final Rect card;
    final double radius;
    final double fade;
    final Color surface;
    if (morph) {
      t = _curve.value;
      card = Rect.lerp(origin.card, dragged, t)!;
      radius = lerpDouble(PlantTile.radius, dragRadius, t)!;
      fade = 1;
      surface = Color.lerp(ext.surface2, theme.scaffoldBackgroundColor, t)!;
    } else {
      t = 1;
      card = dragged;
      radius = dragRadius;
      fade = Curves.easeOut.transform(widget.animation.value);
      surface = theme.scaffoldBackgroundColor;
    }
    final scale = card.width / size.width;
    final dim = (morph ? t : (d > 0 ? 1.0 : 0.0)) * (1 - pull);

    Widget? flying;
    // From the first frame of the way back too, where t is still 1.
    final flight = t < 1 || widget.animation.status == AnimationStatus.reverse;
    if (morph && flight && plant != null) {
      // Where the page's photo is now: scrolled up by the page's scroll,
      // above the top edge when scrolled off (the card clips it).
      final photo = PlantScreen.photoRectFor(
        size,
        MediaQuery.paddingOf(context),
      ).shift(Offset(0, -_scrolled));
      final end = Rect.fromLTWH(
        dragged.left + photo.left * dragScale,
        dragged.top + photo.top * dragScale,
        photo.width * dragScale,
        photo.height * dragScale,
      );
      final at = Rect.lerp(origin.photo, end, t)!;
      flying = Positioned.fromRect(
        rect: card,
        child: IgnorePointer(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fromRect(
                  rect: at.shift(-card.topLeft),
                  child: ClipRRect(
                    key: CardMorphPage.flyingPhotoKey,
                    borderRadius: BorderRadius.lerp(
                      const BorderRadius.vertical(
                        top: Radius.circular(PlantTile.radius),
                      ),
                      BorderRadius.circular(
                        PlantScreen.photoRadius * dragScale,
                      ),
                      t,
                    )!,
                    child: PlantPhoto(plant: plant, iconScale: 0.3),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final full = card == Offset.zero & size && radius == 0;
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: ColoredBox(
            color: theme.colorScheme.scrim.withValues(alpha: 0.32 * dim),
          ),
        ),
        Positioned.fromRect(
          rect: card,
          child: Opacity(
            opacity: fade,
            child: ClipRRect(
              key: CardMorphPage.cardKey,
              borderRadius: BorderRadius.circular(radius),
              clipBehavior: full ? Clip.none : Clip.antiAlias,
              child: ColoredBox(
                color: surface,
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: size.width,
                  maxWidth: size.width,
                  minHeight: size.height,
                  maxHeight: size.height,
                  child: Transform.scale(
                    scale: scale,
                    alignment: Alignment.topLeft,
                    child: MorphProgress(t: morph ? t : 1, child: page),
                  ),
                ),
              ),
            ),
          ),
        ),
        ?flying,
      ],
    );
  }
}
