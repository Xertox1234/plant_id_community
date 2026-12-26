/// The soonest event anywhere, at the top of the forum. Ported from
/// web/src/components/forum/NextEventHero.tsx and web/src/hooks/useNextEvent.ts.
library;

import 'dart:async';

import 'package:flutter/material.dart';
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
/// It is above everything else in the forum, so it comes, goes or changes only
/// where that moves nothing being read: with the page at its top, or while the
/// member is elsewhere in the app.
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

  /// The path of the page in view: the forum stays mounted under its own pages
  /// and behind the other tabs.
  String _at = AppRoutes.forum;

  /// The member has come back from elsewhere in the app, and no frame has shown
  /// the forum since.
  bool _isNewVisit = false;

  DateCard? _shown;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _onResume);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final router = GoRouter.maybeOf(context);
    if (identical(router, _router)) return;
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _router = router;
    router?.routerDelegate.addListener(_onRouteChanged);
    _at = _readPath() ?? AppRoutes.forum;
  }

  @override
  void dispose() {
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _lifecycle.dispose();
    super.dispose();
  }

  NextEventProvider get _provider => nextEventProvider(widget.viewer);

  /// Null when there is no route to tell by.
  String? _readPath() {
    final delegate = _router?.routerDelegate;
    if (delegate == null || delegate.currentConfiguration.isEmpty) return null;
    // Not the configuration's uri: a push leaves that at the page underneath.
    return delegate.state.uri.path;
  }

  void _onRouteChanged() {
    final now = mounted ? _readPath() : null;
    if (now == null || now == _at) return;
    final before = _at;
    _at = now;
    if (now != AppRoutes.forum) return;
    // Back from a topic the member is still reading the same page.
    if (!before.startsWith('${AppRoutes.forum}/')) {
      setState(() => _isNewVisit = true);
    }
    _catchUp();
  }

  void _onResume() {
    if (!mounted) return;
    // The phone may have travelled.
    ref.invalidate(viewerZoneProvider);
    if (_at == AppRoutes.forum) _catchUp();
  }

  bool _hasEnded(DateCard card) =>
      !card.endsAt.isAfter(ref.read(eventsClockProvider)());

  /// Asks again if the last answer will not do any more.
  void _catchUp() {
    final next = ref.read(_provider);
    if (next.isLoading) return;
    final card = next.value;
    if (next.hasError || card != null && _hasEnded(card)) {
      ref.invalidate(_provider);
    }
  }

  @override
  Widget build(BuildContext context) {
    // `.value`: it stays through a refresh, and through one that fails.
    final next = ref.watch(_provider).value;
    final zone = ref.watch(viewerZoneProvider);
    final now = ref.watch(eventsClockProvider)();
    final page = Scrollable.of(context).position;
    final isScrolled = page.hasPixels && page.pixels > 0;
    if (!isScrolled || _isNewVisit) {
      _shown = !zone.hasValue || next == null || _hasEnded(next) ? null : next;
    }
    _isNewVisit = false;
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
