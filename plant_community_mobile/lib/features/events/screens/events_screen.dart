import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/routing/main_shell.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../services/user_profile_service.dart';
import '../../../shared/widgets/canopy_surfaces.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../forum/providers/forum_providers.dart'
    show PagedList, forumViewerProvider;
import '../../forum/widgets/forum_style.dart';
import '../models/event.dart';
import '../providers/events_providers.dart';
import '../services/events_api.dart';
import '../utils/event_dates.dart';
import '../utils/event_errors.dart';
import '../utils/events_clock.dart';
import '../utils/load_failure.dart';
import '../utils/viewer_zone.dart';
import '../widgets/event_card.dart';
import '../widgets/event_day.dart';
import '../widgets/event_parts.dart';
import '../widgets/event_sheets.dart';

/// The Events tab: every date as a timeline by day.
class EventsScreen extends ConsumerStatefulWidget {
  const EventsScreen({super.key});

  @override
  ConsumerState<EventsScreen> createState() => _EventsScreenState();
}

class _EventsScreenState extends ConsumerState<EventsScreen> {
  /// How far below the screen the list is built, and so how far before its end
  /// the next page is asked for.
  static const _ahead = 600.0;

  late final AppLifecycleListener _lifecycle;
  GoRouter? _router;

  /// Whether this is the page on screen: tabs stay mounted, and an event opens
  /// above the list.
  bool _isOnTop = true;

  /// The next page failed, and is asked for again only when told to.
  bool _moreFailed = false;

  /// See [hasFailed].
  StackTrace? _asked;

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
    // A link can open an event with this list built underneath.
    _isOnTop = _readIsOnTop() ?? true;
  }

  @override
  void dispose() {
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _lifecycle.dispose();
    super.dispose();
  }

  String? get _viewer => ref.read(forumViewerProvider);

  EventsListProvider get _provider =>
      eventsListProvider(ref.read(eventsFilterProvider), _viewer);

  /// Null when there is no route to tell by.
  bool? _readIsOnTop() {
    final delegate = _router?.routerDelegate;
    if (delegate == null || delegate.currentConfiguration.isEmpty) return null;
    // Not the configuration's uri: a push leaves that at the page underneath.
    return delegate.state.uri.path == AppRoutes.events;
  }

  void _onRouteChanged() {
    final isOnTop = mounted ? _readIsOnTop() : null;
    if (isOnTop == null || isOnTop == _isOnTop) return;
    _isOnTop = isOnTop;
    if (isOnTop) _onReturn();
  }

  void _onResume() {
    if (!mounted) return;
    // The phone may have travelled.
    ref.invalidate(viewerZoneProvider);
    if (_isOnTop) _onReturn();
  }

  /// The list is shown again, maybe days later.
  void _onReturn() {
    // For the time, which `build` reads.
    setState(() {});
    final options = eventOptionsProvider(_viewer);
    // One already on its way will do.
    if (!ref.read(options).isLoading) ref.invalidate(options);
    _reread().ignore();
  }

  /// Quietly: nobody asked for it, and the rows stay if it fails.
  Future<void> _reread() async {
    final provider = _provider;
    final before = ref.read(provider).value;
    final now = ref.read(eventsClockProvider)();
    final hasEnded =
        ref.read(eventsFilterProvider).when == EventsWhen.upcoming &&
        (before?.items ?? const []).any((row) => !row.endsAt.isAfter(now));
    final list = ref.read(provider.notifier);
    await (hasEnded ? list.refresh() : list.catchUp());
    // `catchUp` may have had nothing to do.
    if (!mounted || provider != _provider) return;
    if (identical(ref.read(provider).value, before)) return;
    setState(() => _moreFailed = false);
  }

  void _say(Object error, {EdgeInsets? margin}) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(eventErrorText(error)), margin: margin),
    );

  Future<void> _refresh() async {
    final provider = _provider;
    ref.invalidate(eventOptionsProvider(_viewer));
    setState(() => _asked = ref.read(provider).stackTrace);
    try {
      await ref.read(provider.notifier).refresh();
      if (mounted && provider == _provider) {
        setState(() => _moreFailed = false);
      }
    } catch (e) {
      // Of no interest once another list is on screen.
      if (!mounted || provider != _provider) return;
      // Above the corner button. The bar is the shell's and the button this
      // page's, so nothing keeps them apart.
      _say(
        e,
        margin: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          0,
          AppSpacing.md,
          MainShell.fabClearance + AppSpacing.sm,
        ),
      );
    }
  }

  Future<void> _loadMore() async {
    final provider = _provider;
    if (_moreFailed) setState(() => _moreFailed = false);
    try {
      await ref.read(provider.notifier).loadMore();
    } catch (e) {
      if (!mounted || provider != _provider) return;
      setState(() => _moreFailed = true);
      // Not above the corner button: "Try again" is there.
      _say(e);
    }
  }

  void _filter(EventFilters filters) {
    _moreFailed = false;
    ref.read(eventsFilterProvider.notifier).set(filters);
  }

  void _open(DateCard card) =>
      context.push(eventPath(card.event.slug, date: card.uuid));

  @override
  Widget build(BuildContext context) {
    ref.listen(forumViewerProvider, (_, _) => _moreFailed = false);
    final viewer = ref.watch(forumViewerProvider);
    final filters = ref.watch(eventsFilterProvider);
    final list = ref.watch(eventsListProvider(filters, viewer));
    final options = ref.watch(eventOptionsProvider(viewer)).value;
    return Scaffold(
      appBar: AppBar(title: const Text('Events')),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: CustomScrollView(
            scrollCacheExtent: const ScrollCacheExtent.pixels(_ahead),
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: _Filters(
                  viewer: viewer,
                  filters: filters,
                  onChanged: _filter,
                ),
              ),
              if (viewer != null && options != null && !options.canCreate)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      0,
                      AppSpacing.md,
                      AppSpacing.md,
                    ),
                    child: Text(
                      'Want to list a market or a sale? Hosting events comes '
                      'with a premium account.',
                      style: AppTypography.body.copyWith(
                        color: context.canopy.ink2,
                      ),
                    ),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.md,
                  AppSpacing.md + MainShell.fabClearance,
                ),
                sliver: _body(list, filters, viewer),
              ),
            ],
          ),
        ),
      ),
      // One button in the corner: for whoever cannot host, or while that is not
      // known, the app's own.
      floatingActionButton: options?.canCreate ?? false
          ? FloatingActionButton.extended(
              heroTag: 'createEventFab',
              onPressed: () => context.push(newEventPath),
              icon: const Icon(LucideIcons.plus, size: 15),
              label: const Text('Create event'),
            )
          : const IdentifyFab(heroTag: 'eventsIdentifyFab'),
    );
  }

  Widget _body(
    AsyncValue<PagedList<DateCard>> list,
    EventFilters filters,
    String? viewer,
  ) {
    if (hasFailed(list, asked: _asked)) {
      final error = list.error;
      final isChosen = filters.category != null || filters.city != null;
      // The server refuses a value it could never match, such as a category
      // that is gone.
      final isRefused = error is EventFailure && error.status == 400;
      return SliverToBoxAdapter(
        child: isRefused && isChosen
            ? _Empty(filters: filters, onClear: _clear)
            : Trouble(
                icon: null,
                title: 'Events didn’t load',
                lines: [eventErrorText(error ?? '')],
                action: 'Try again',
                onAction: _refresh,
              ),
      );
    }
    final zone = ref.watch(viewerZoneProvider);
    final paged = list.value;
    if (paged == null || !zone.hasValue) {
      return const SliverToBoxAdapter(child: _Skeleton());
    }
    final now = ref.watch(eventsClockProvider)();
    final username = viewer == null
        ? null
        : ref.watch(
            userProfileServiceProvider.select((s) => s.value?.username),
          );
    final timeline = eventTimeline(
      paged.items,
      when: filters.when,
      now: now,
      viewerZone: zone.value,
    );
    // Every row loaded so far can be over while there are more to load.
    if (timeline.live.isEmpty && timeline.days.isEmpty && !paged.hasMore) {
      return SliverToBoxAdapter(
        child: _Empty(filters: filters, onClear: _clear),
      );
    }

    List<Widget> cards(List<DateCard> rows) => [
      for (final row in rows)
        EventCard(
          key: ValueKey(row.uuid),
          card: row,
          now: now,
          viewerZone: zone.value,
          hosting:
              filters.mine == MineFilter.hosting ||
              row.event.host.username == username,
          onTap: () => _open(row),
        ),
    ];
    final sections = <Widget Function()>[
      if (timeline.live.isNotEmpty)
        () => EventDay(
          key: const ValueKey('live'),
          title: 'Happening now',
          live: true,
          cards: cards(timeline.live),
        ),
      for (final MapEntry(:key, value: rows) in timeline.days)
        () {
          final (:date, :weekday) = dayHeading(key, now: now);
          return EventDay(
            key: ValueKey(key),
            title: date,
            weekday: weekday,
            cards: cards(rows),
          );
        },
      if (paged.hasMore)
        () => _More(
          key: const ValueKey('more'),
          onNear: _moreFailed ? null : _loadMore,
          onRetry: _loadMore,
        ),
    ];
    return SliverList.builder(
      itemCount: sections.length,
      itemBuilder: (_, i) => sections[i](),
    );
  }

  void _clear() =>
      _filter(EventFilters(when: ref.read(eventsFilterProvider).when));
}

/// When, then a row of pills: which city, whose events and what kind.
class _Filters extends ConsumerWidget {
  const _Filters({
    required this.viewer,
    required this.filters,
    required this.onChanged,
  });

  final String? viewer;
  final EventFilters filters;
  final ValueChanged<EventFilters> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Absent while they load, or if they fail: the list does without.
    final options = ref.watch(eventOptionsProvider(viewer)).value;
    final categories = options?.categories ?? const [];
    final when = filters.when;
    final EventFilters(:category, :city, :mine) = filters;
    final mayHost =
        options != null && (options.canCreate || options.hasHosted) ||
        mine == MineFilter.hosting;

    Widget whose(String label, MineFilter value) => Pill(
      label: label,
      on: mine == value,
      onTap: () => onChanged(
        EventFilters(
          when: when,
          category: category,
          city: city,
          mine: mine == value ? null : value,
        ),
      ),
    );
    Widget kind(String label, String slug) => Pill(
      label: label,
      on: category == slug,
      onTap: () => onChanged(
        EventFilters(
          when: when,
          category: category == slug ? null : slug,
          city: city,
          mine: mine,
        ),
      ),
    );
    final pills = [
      Pill(
        label: city == null
            ? 'All cities'
            : options?.cities.where((c) => c.key == city).firstOrNull?.label ??
                  'Selected city',
        drop: true,
        on: city != null,
        onTap: () => _pickCity(context, ref),
      ),
      if (viewer != null) whose('Attending', MineFilter.attending),
      if (viewer != null && mayHost) whose('Hosting', MineFilter.hosting),
      // One that is not listed still shows, so that it can be taken off.
      if (category != null && !categories.any((c) => c.slug == category))
        kind('Selected category', category),
      for (final c in categories) kind(c.name, c.slug),
    ];
    // A pill is 40 to look at and 48 to press, so the gaps round the row are 4
    // less than they look.
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Two(
              first: 'Upcoming',
              second: 'Past',
              isFirst: when == EventsWhen.upcoming,
              onChanged: (isFirst) => onChanged(
                EventFilters(
                  when: isFirst ? EventsWhen.upcoming : EventsWhen.past,
                  category: category,
                  city: city,
                  mine: mine,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Row(spacing: 8, children: pills),
          ),
        ],
      ),
    );
  }

  Future<void> _pickCity(BuildContext context, WidgetRef ref) async {
    final picked = await showEventSheet<_PickedCity>(
      context,
      builder: (_) => _CitySheet(viewer: viewer, city: filters.city),
    );
    if (picked == null || !context.mounted) return;
    // The session can end while the sheet is open, and the filters with it.
    if (ref.read(forumViewerProvider) != viewer) return;
    final current = ref.read(eventsFilterProvider);
    if (picked.key == current.city) return;
    onChanged(
      EventFilters(
        when: current.when,
        category: current.category,
        city: picked.key,
        mine: current.mine,
      ),
    );
  }
}

/// A null key is all cities; no answer at all is a sheet that was closed.
typedef _PickedCity = ({String? key});

class _CitySheet extends ConsumerStatefulWidget {
  const _CitySheet({required this.viewer, required this.city});

  final String? viewer;
  final String? city;

  @override
  ConsumerState<_CitySheet> createState() => _CitySheetState();
}

class _CitySheetState extends ConsumerState<_CitySheet> {
  /// See [hasFailed].
  StackTrace? _asked;

  @override
  Widget build(BuildContext context) {
    // It was opened for someone else.
    ref.listen(forumViewerProvider, (_, _) {
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).pop();
      }
    });
    final provider = eventOptionsProvider(widget.viewer);
    final options = ref.watch(provider);
    final cities = options.value?.cities;
    Widget choice(String label, String? key) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: PickRow(
        title: label,
        selected: key == widget.city,
        onTap: () => Navigator.of(context).pop<_PickedCity>((key: key)),
      ),
    );
    return EventSheet(
      title: 'City',
      confirm: null,
      back: null,
      children: [
        const SizedBox(height: 8),
        choice('All cities', null),
        if (cities != null)
          for (final c in cities) choice(c.label, c.key)
        else if (hasFailed(options, asked: _asked))
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Trouble(
              icon: null,
              title: 'Cities didn’t load',
              lines: [eventErrorText(options.error ?? '')],
              action: 'Try again',
              onAction: () {
                setState(() => _asked = options.stackTrace);
                ref.invalidate(provider);
              },
            ),
          )
        else
          const _Spinner('Loading cities'),
      ],
    );
  }
}

/// Nothing to list, and why.
class _Empty extends StatelessWidget {
  const _Empty({required this.filters, required this.onClear});

  final EventFilters filters;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final EventFilters(:category, :city, :mine) = filters;
    final isPast = filters.when == EventsWhen.past;
    final noMatch = category != null || city != null;
    final (title, body) = noMatch
        ? (
            'No events match',
            'Try another city or clear the filters to see '
                '${isPast ? 'every past event' : 'everything coming up'}.',
          )
        : switch ((mine, isPast)) {
            (null, false) => (
              'No events coming up',
              'Markets, plant swaps and store sales show up here.',
            ),
            (null, true) => (
              'No past events',
              'Events move here once they are over.',
            ),
            (MineFilter.attending, false) => (
              'You’re not attending anything yet',
              'Events you say you’re attending show up here.',
            ),
            (MineFilter.attending, true) => (
              'No past events you attended',
              'Events you went to are kept here.',
            ),
            (MineFilter.hosting, false) => (
              'You have no events coming up',
              'Events you host show up here.',
            ),
            (MineFilter.hosting, true) => (
              'No past events you hosted',
              'Your events move here once they are over.',
            ),
          };
    return Padding(
      padding: const EdgeInsets.only(top: 40),
      child: Column(
        children: [
          ForumEmptyState(
            icon: LucideIcons.calendarDays,
            title: title,
            body: body,
          ),
          if (noMatch)
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: ClayButton(
                label: 'Clear filters',
                variant: ClayButtonVariant.outline,
                size: ClayButtonSize.medium,
                wrap: true,
                onPressed: onClear,
              ),
            ),
        ],
      ),
    );
  }
}

/// The end of the list while there is more. It is built only when the reader
/// comes near, so that is when it asks for the next page.
class _More extends StatelessWidget {
  const _More({super.key, required this.onNear, required this.onRetry});

  /// Null once that has failed: [onRetry] is offered instead.
  final VoidCallback? onNear;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final ask = onNear;
    if (ask != null) {
      // Again after each page that leaves this near. It changes the list, so
      // not while that is being built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) ask();
      });
      return const _Spinner('Loading more events');
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: ClayButton(
          label: 'Try again',
          variant: ClayButtonVariant.outline,
          size: ClayButtonSize.medium,
          wrap: true,
          onPressed: onRetry,
        ),
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: Center(
      child: SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(strokeWidth: 2, semanticsLabel: label),
      ),
    ),
  );
}

/// Three days with a card each, before the first answer.
class _Skeleton extends StatelessWidget {
  const _Skeleton();

  @override
  Widget build(BuildContext context) {
    final fill = context.canopy.surface3;
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(AppSpacing.rXs),
      ),
    );
    final card = CanopyCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 9,
              children: [
                bar(70, 12),
                bar(170, 18),
                bar(150, 12),
                bar(110, 12),
                bar(80, 12),
              ],
            ),
          ),
          Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(AppSpacing.rSm),
            ),
          ),
        ],
      ),
    );
    return Semantics(
      container: true,
      label: 'Loading events',
      child: ExcludeSemantics(
        child: Column(
          children: [
            for (var i = 0; i < 3; i++) EventDay(title: '', cards: [card]),
          ],
        ),
      ),
    );
  }
}
