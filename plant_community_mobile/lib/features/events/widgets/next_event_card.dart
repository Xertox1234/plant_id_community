/// The soonest event anywhere, at the top of the forum. Ported from
/// web/src/components/forum/NextEventHero.tsx and web/src/hooks/useNextEvent.ts.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../shared/widgets/canopy_surfaces.dart';
import '../../forum/widgets/forum_style.dart';
import '../models/event.dart';
import '../providers/events_providers.dart';
import '../utils/event_dates.dart';
import '../utils/event_rows.dart';
import '../utils/events_clock.dart';
import '../utils/viewer_zone.dart';
import 'event_cover.dart';
import 'event_parts.dart';

/// "Next event" and its card, with the gap below; nothing while there is none to
/// show, whatever the reason.
///
/// It is above everything else in the forum, so another event, the first or none
/// at all waits while the page is scrolled: until the page is at its top, or for
/// the next visit from elsewhere in the app. What becomes of the event on the
/// card shows at once.
class NextEventSection extends ConsumerStatefulWidget {
  /// Give it a key of [viewer], so that a new one starts fresh.
  const NextEventSection({super.key, required this.viewer});

  /// `forumViewerProvider`'s value.
  final String? viewer;

  @override
  ConsumerState<NextEventSection> createState() => _NextEventSectionState();
}

class _NextEventSectionState extends ConsumerState<NextEventSection> {
  late final AppLifecycleListener _lifecycle;
  GoRouter? _router;
  ScrollPosition? _page;

  /// The path of the page in view: the forum stays mounted under its own pages
  /// and behind the other tabs.
  String _at = AppRoutes.forum;

  /// The member has been on another tab since the forum was last in view, maybe
  /// from one of its own pages.
  bool _wasAway = false;

  /// The member has come back from elsewhere in the app, and has neither scrolled
  /// nor been shown what was asked for then.
  bool _isNewVisit = false;

  /// The app was opened again with another page in view, so this one has to ask
  /// when it is returned to.
  bool _isAskDue = false;

  bool _wasScrolled = false;
  DateCard? _shown;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _onResume);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final page = Scrollable.of(context).position;
    if (!identical(page, _page)) {
      _page?.removeListener(_onScroll);
      _page = page..addListener(_onScroll);
      _wasScrolled = _isScrolled;
    }
    final router = GoRouter.maybeOf(context);
    if (identical(router, _router)) return;
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _router = router;
    router?.routerDelegate.addListener(_onRouteChanged);
    _at = _readPath() ?? AppRoutes.forum;
  }

  @override
  void dispose() {
    _page?.removeListener(_onScroll);
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _lifecycle.dispose();
    super.dispose();
  }

  NextEventProvider get _provider => nextEventProvider(widget.viewer);

  bool get _isScrolled {
    final page = _page;
    return page != null && page.hasPixels && page.pixels > 0;
  }

  void _onScroll() {
    // By the reader, not by the page growing or shrinking.
    if (_page!.userScrollDirection != ScrollDirection.idle) _isNewVisit = false;
    final isScrolled = _isScrolled;
    if (isScrolled == _wasScrolled) return;
    _wasScrolled = isScrolled;
    // What has waited for this can show.
    if (!isScrolled) setState(() {});
  }

  /// Null when there is no route to tell by.
  String? _readPath() {
    final delegate = _router?.routerDelegate;
    if (delegate == null || delegate.currentConfiguration.isEmpty) return null;
    // Not the configuration's uri: a push leaves that at the page underneath.
    return delegate.state.uri.path;
  }

  static bool _isInForum(String path) =>
      path == AppRoutes.forum || path.startsWith('${AppRoutes.forum}/');

  void _onRouteChanged() {
    final now = mounted ? _readPath() : null;
    if (now == null || now == _at) return;
    final before = _at;
    _at = now;
    // The page underneath, which stays the forum's under one pushed over it.
    final tab = _router!.routerDelegate.currentConfiguration.uri.path;
    if (!_isInForum(tab)) _wasAway = true;
    if (now != AppRoutes.forum) {
      _isNewVisit = false;
      return;
    }
    final isAskDue = _isAskDue;
    _isAskDue = false;
    // Back from a topic the member is still reading the same page.
    if (_wasAway || !_isInForum(before)) {
      _wasAway = false;
      unawaited(_visit());
    } else {
      final next = ref.read(_provider);
      final card = next.value;
      if (isAskDue || next.hasError || card != null && _hasEnded(card)) {
        _askAgain();
      }
    }
  }

  /// Something may have changed elsewhere, so it is asked for again. The card
  /// stays meanwhile, and if that fails.
  Future<void> _visit() async {
    setState(() => _isNewVisit = true);
    try {
      await ref.read(_provider.notifier).catchUp();
    } catch (_) {
      return;
    }
    if (!mounted || !_isNewVisit) return;
    setState(() {
      _shown = _next;
      _isNewVisit = false;
    });
  }

  void _askAgain() => ref.read(_provider.notifier).catchUp().ignore();

  void _onResume() {
    if (!mounted) return;
    // The phone may have travelled.
    ref.invalidate(viewerZoneProvider);
    // For the time, which `build` reads.
    setState(() {});
    if (_at == AppRoutes.forum) {
      _askAgain();
    } else {
      _isAskDue = true;
    }
  }

  bool _hasEnded(DateCard card) =>
      !card.endsAt.isAfter(ref.read(eventsClockProvider)());

  /// What there is to show, as far as is known.
  DateCard? get _next {
    // `.value`: it stays through a first read that is tried again.
    final next = ref.read(_provider).value;
    final hasZone = ref.read(viewerZoneProvider).hasValue;
    return !hasZone || next == null || _hasEnded(next) ? null : next;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(_provider);
    final zone = ref.watch(viewerZoneProvider);
    final now = ref.watch(eventsClockProvider)();
    final next = _next;
    final isSame = next != null && next.uuid == _shown?.uuid;
    if (isSame || !_isScrolled || _isNewVisit) _shown = next;
    final card = _shown;
    if (card == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: forumSectionGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const ForumSectionHeader('Next event'),
          NextEventCard(
            card: card,
            now: now,
            viewerZone: zone.value,
            onTap: () => unawaited(
              context.push(eventPath(card.event.slug, date: card.uuid)),
            ),
          ),
        ],
      ),
    );
  }
}

/// The whole card opens the date, and is one button to a screen reader.
class NextEventCard extends StatelessWidget {
  const NextEventCard({
    super.key,
    required this.card,
    required this.now,
    required this.viewerZone,
    required this.onTap,
  });

  final DateCard card;
  final DateTime now;
  final String? viewerZone;
  final VoidCallback onTap;

  /// "Sat, Dec 26, 9:00 AM", with whose time it is if that is not plain: the
  /// event can be anywhere.
  String get _when {
    final event = card.event;
    final time = cardTime(card, event, now: now, viewerZone: viewerZone);
    // Its first day is over.
    if (isHappeningNow(card, now: now)) return time;
    final day = dayText(
      card,
      event,
      DayStyle.short,
      viewerZone: viewerZone,
      now: now,
    );
    // Online, the time has said so.
    final note = event.isOnline
        ? ''
        : zoneNote(event, card, viewerZone: viewerZone);
    return ['$day, $time', if (note.isNotEmpty) note].join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final event = card.event;
    final place = event.isOnline ? 'Online' : placeText(event);
    final count = '${card.attendingCount} attending';
    final small = AppTypography.bodySm.copyWith(color: context.canopy.ink2);
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_when, style: small.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 3),
        Text(
          event.title,
          style: AppTypography.h3.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        if (place.isNotEmpty) ...[
          const SizedBox(height: 8),
          Line(
            icon: event.isOnline ? LucideIcons.video : LucideIcons.mapPin,
            text: place,
            style: AppTypography.bodySm,
          ),
        ],
        const SizedBox(height: 8),
        Text(count, style: small),
      ],
    );

    // As on the Events tab: beside words this large, the photo would leave them
    // no room.
    final above = textScaleOf(context) > 1.4;
    final photo = EventCover(
      url: event.coverUrl,
      categorySlug: event.category.slug,
      width: above ? null : 104,
      height: above ? 110 : 104,
      radius: AppSpacing.rSm,
      iconSize: 36,
    );
    return Semantics(
      container: true,
      button: true,
      label: [
        event.title,
        _when,
        if (place.isNotEmpty) place,
        count,
      ].join(', '),
      onTap: onTap,
      excludeSemantics: true,
      child: CanopyCard(
        onTap: onTap,
        padding: const EdgeInsets.all(14),
        child: above
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [photo, const SizedBox(height: 12), words],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: words),
                  const SizedBox(width: 12),
                  photo,
                ],
              ),
      ),
    );
  }
}
