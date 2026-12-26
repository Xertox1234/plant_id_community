import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/constants/app_spacing.dart';
import '../../../core/routing/app_router.dart';
import '../../../core/routing/main_shell.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/green_thumb_extension.dart';
import '../../../services/user_profile_service.dart';
import '../../../shared/widgets/clay_button.dart';
import '../../auth/return_address.dart';
import '../../forum/providers/forum_providers.dart' show forumViewerProvider;
import '../../forum/services/forum_link_launcher.dart' show openableForumLink;
import '../../forum/widgets/forum_style.dart';
import '../models/event.dart';
import '../providers/events_providers.dart';
import '../providers/host_actions.dart';
import '../providers/shown_event.dart';
import '../services/event_openers.dart';
import '../services/events_api.dart';
import '../utils/event_dates.dart';
import '../utils/event_errors.dart';
import '../utils/event_rows.dart';
import '../utils/events_clock.dart';
import '../utils/load_failure.dart';
import '../utils/viewer_zone.dart';
import '../widgets/event_cover.dart';
import '../widgets/event_facts.dart';
import '../widgets/event_parts.dart';
import '../widgets/host_bar.dart';
import '../widgets/host_sheets.dart';
import '../widgets/other_dates.dart';
import '../widgets/photo_notice.dart';
import '../widgets/reply_card.dart';
import '../widgets/report_sheet.dart';

/// One event, on [date] (a date's uuid) or on its next one.
class EventScreen extends ConsumerStatefulWidget {
  const EventScreen({super.key, required this.slug, this.date});

  final String slug;
  final String? date;

  @override
  ConsumerState<EventScreen> createState() => _EventScreenState();
}

class _EventScreenState extends ConsumerState<EventScreen> {
  final _scroll = ScrollController();

  /// Takes focus when another date is chosen: the row pressed is gone then.
  final _dateFocus = FocusNode(skipTraversal: true);
  final _dateKey = GlobalKey();

  late final AppLifecycleListener _lifecycle;
  late final ShownEvent _shownEvent;
  GoRouter? _router;

  /// The date asked for, which the event may not have, and once the event is
  /// there the one on screen: see [_keepDate]. The page's address follows it.
  late String? _date = widget.date;

  /// The date that was chosen, here or by whoever opened the page.
  String? _chosen;

  /// Whether the event has been asked for [_date].
  bool _isLookedUp = false;

  /// The dates asked for that are gone.
  Set<String> _gone = const {};

  /// The viewer whose event was last asked for. Behind another page or tab it
  /// stays the old one: the new one's event, read from there, would have no
  /// date, and nothing to keep it.
  late String? _loadedFor = _viewer;

  /// See [hasFailed].
  StackTrace? _asked;

  bool _isCalendarBusy = false;
  Timer? _calendarTimer;

  @override
  void initState() {
    super.initState();
    _chosen = widget.date;
    _shownEvent = ref.read(shownEventProvider.notifier);
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final router = GoRouter.maybeOf(context);
    if (identical(router, _router)) return;
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _router = router;
    router?.routerDelegate.addListener(_onRouteChanged);
  }

  @override
  void didUpdateWidget(EventScreen old) {
    super.didUpdateWidget(old);
    if (widget.date == old.date || widget.date == _date) return;
    _date = _chosen = widget.date;
    _gone = const {};
    unawaited(_load());
  }

  @override
  void dispose() {
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _lifecycle.dispose();
    _calendarTimer?.cancel();
    _scroll.dispose();
    _dateFocus.dispose();
    // Not now: the tree is being built.
    final shownEvent = _shownEvent;
    scheduleMicrotask(() => shownEvent.hide(this));
    super.dispose();
  }

  String? get _viewer => ref.read(forumViewerProvider);

  EventDetailNotifierProvider get _provider =>
      eventDetailProvider(widget.slug, _viewer);

  /// The date on screen.
  EventDateRow? get _row {
    final event = ref.read(_provider).value;
    return event == null ? null : shownDate(event, _date);
  }

  EventAttendeesProvider? get _attendees {
    final (viewer, row) = (_viewer, _row);
    return viewer == null || row == null
        ? null
        : eventAttendeesProvider(widget.slug, row.uuid, viewer);
  }

  /// Whether this is the page in view. True where there is no router to ask.
  bool get _isOnTop {
    final delegate = _router?.routerDelegate;
    if (delegate == null || delegate.currentConfiguration.isEmpty) return true;
    return delegate.state.pageKey == GoRouterState.of(context).pageKey;
  }

  void _onRouteChanged() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _tellShown());

  /// Tells [shownEventProvider] what is in view.
  void _tellShown() {
    if (!mounted) return;
    _keepDate();
    if (!_isOnTop) return _shownEvent.hide(this);
    if (_viewer != _loadedFor) return;
    if (_isGone(ref.read(_provider).error)) return _shownEvent.hide(this);
    _shownEvent.show(this, (
      slug: widget.slug,
      date: _row?.uuid ?? _date,
    ), insteadOf: _gone);
  }

  /// Holds on to the date on screen, whether or not it was asked for: with a
  /// new next date, a reply would be to another day than the one just read.
  void _keepDate() {
    if (!_isLookedUp || _viewer != _loadedFor) return;
    final detail = ref.read(_provider);
    final row = _row;
    if (row == null || _isGone(detail.error)) return;
    if (row.uuid != _date) {
      _gone = {..._gone, ?_date};
      _date = row.uuid;
      // It is there: this only says which one to ask for from now on.
      ref.read(_provider.notifier).load(_date).ignore();
    }
    _showAddress();
  }

  /// Puts [_date] in the page's address. The same page to the router, so that
  /// coming back from sign-in finds it.
  void _showAddress() {
    final router = _router;
    if (router == null || !_isOnTop) return;
    if (router.state.uri.queryParameters['date'] == _date) return;
    router.replace<void>(eventPath(widget.slug, date: _date));
  }

  static bool _isGone(Object? error) =>
      error is EventFailure && error.kind == FailureKind.gone;

  void _onResume() {
    if (!mounted) return;
    // The phone may have travelled, and time has passed.
    ref.invalidate(viewerZoneProvider);
    setState(() {});
    if (_viewer != _loadedFor) return;
    final row = _row;
    if (row == null) return;
    final attendees = _attendees;
    if (attendees != null && ref.read(attendees.exists)) {
      ref.read(attendees.notifier).catchUp().ignore();
    }
    // Quietly: nobody asked for it.
    if (_isOver(ref.read(_provider).requireValue, row) != _listsAsOver(row)) {
      ref.read(_provider.notifier).refresh(_date).ignore();
    }
  }

  bool _listsAsOver(EventDateRow row) => ref
      .read(_provider)
      .requireValue
      .pastDates
      .any((past) => past.uuid == row.uuid);

  bool _isOver(EventDetail event, EventDateRow row) =>
      isOver(event, row, ref.read(eventsClockProvider)());

  void _say(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  void _announce(String text) => SemanticsService.sendAnnouncement(
    View.of(context),
    text,
    Directionality.of(context),
  );

  /// Makes sure the event has the date asked for.
  Future<void> _load() async {
    final (provider, date) = (_provider, _date);
    _isLookedUp = false;
    try {
      await ref.read(provider.notifier).load(date);
      _onLookedUp(provider, date);
    } catch (e) {
      if (mounted && provider == _provider) _say(eventErrorText(e));
    }
  }

  void _onLookedUp(EventDetailNotifierProvider provider, String? date) {
    if (!mounted || provider != _provider || date != _date) return;
    _isLookedUp = true;
    _tellShown();
  }

  Future<void> _refresh() async {
    final (provider, date) = (_provider, _date);
    final attendees = _attendees;
    setState(() => _asked = ref.read(provider).stackTrace);
    try {
      await Future.wait<void>([
        ref.read(provider.notifier).refresh(date),
        if (attendees != null && ref.read(attendees.exists))
          ref.read(attendees.notifier).refresh(),
      ]);
      _onLookedUp(provider, date);
    } catch (e) {
      if (!mounted || provider != _provider) return;
      if (!_isGone(ref.read(provider).error)) _say(eventErrorText(e));
    }
  }

  /// Shows [uuid] here, and at this page's address.
  void _setDate(String uuid) {
    setState(() => _date = _chosen = uuid);
    _gone = const {};
    unawaited(_load());
    _showAddress();
  }

  void _pick(String uuid) {
    ref.read(eventRepliesProvider(widget.slug, _viewer).notifier).leaveDate();
    _setDate(uuid);
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(0);
    } else {
      unawaited(
        _scroll.animateTo(
          0,
          duration: Durations.medium2,
          curve: Easing.standard,
        ),
      );
    }
    _dateFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _dateKey.currentContext?.findRenderObject()?.sendSemanticsEvent(
        const FocusSemanticEvent(),
      ),
    );
  }

  /// At once: an edit comes back to a page that may be scrolled down.
  void _toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _reply(EventDateRow row, Reply pressed) {
    final viewer = _viewer;
    if (viewer == null) {
      unawaited(pushSignIn(context, from: eventPath(widget.slug, date: _date)));
      return;
    }
    unawaited(
      ref
          .read(eventRepliesProvider(widget.slug, viewer).notifier)
          .send(row, pressed),
    );
  }

  void _onReplyFailure(ReplyFailure failure) {
    final row = failure.row;
    final event = ref.read(_provider).value;
    final isHere = _row?.uuid == row.uuid;
    // The date stays on screen, though the event may have another next one now.
    if (failure.isClosed && isHere && _date != row.uuid) _setDate(row.uuid);
    final day = isHere || failure.isDateGone || event == null
        ? ''
        : '${_day(row, event)}: ';
    _announce('$day${failure.text}');
  }

  /// What the host did is said at the top, wherever they did it from.
  void _onHostSaid(String text) {
    _toTop();
    _announce(text);
  }

  String _day(EventDateRow row, EventDetail event) => dayText(
    row,
    event,
    DayStyle.long,
    viewerZone: ref.read(viewerZoneProvider).value,
    now: ref.read(eventsClockProvider)(),
  );

  Future<void> _open(Uri uri, String failure) async {
    var opened = false;
    try {
      opened = await ref.read(eventBrowserProvider)(uri);
    } catch (_) {}
    if (!opened && mounted) _say(failure);
  }

  Future<void> _addToCalendar(EventDetail event, EventDateRow row) async {
    if (_isCalendarBusy) return;
    _isCalendarBusy = true;
    var opened = false;
    String? failure;
    var isEarly = true;
    _calendarTimer = Timer(
      const Duration(milliseconds: 500),
      () => isEarly = false,
    );
    try {
      opened = await ref.read(eventCalendarProvider)(
        CalendarEntry.of(event, row),
      );
      if (!opened) {
        if (defaultTargetPlatform == TargetPlatform.android) {
          failure = 'Couldn’t find a calendar app.';
        } else if (isEarly) {
          // An iPhone also answers no to a cancel, which is not a failure, but
          // only once its screen has come and gone. A no at once is
          // access refused earlier or, rarely, no window to show it in.
          failure =
              'Couldn’t open your calendar. '
              'Check that calendar access is on in Settings.';
        }
      }
    } catch (_) {
      failure = 'Couldn’t open your calendar.';
    } finally {
      _calendarTimer?.cancel();
    }
    if (!mounted) return;
    if (failure != null) _say(failure);
    if (!opened) {
      _isCalendarBusy = false;
      return;
    }
    // Android answers before its calendar covers the button.
    _calendarTimer = Timer(
      const Duration(seconds: 1),
      () => _isCalendarBusy = false,
    );
  }

  Future<void> _share(BuildContext button) async {
    final box = button.findRenderObject()! as RenderBox;
    final uuid = _row?.uuid;
    final next = ref.read(_provider).value?.nextDate;
    // Without a date the link opens the next one.
    final isNamed = uuid == _chosen || next != null && next.uuid != uuid;
    try {
      await ref.read(eventShareProvider)(
        eventWebUri(widget.slug, date: isNamed ? uuid : null),
        box.localToGlobal(Offset.zero) & box.size,
      );
    } catch (e) {
      if (mounted) _say(eventErrorText(e));
    }
  }

  Future<void> _report() async {
    // The session can end with the menu open.
    if (_viewer == null) return;
    final provider = _provider;
    final end = await showReportSheet(context, widget.slug);
    if (end == null || !mounted || provider != _provider) return;
    switch (end) {
      case ReportEnd.sent:
        ref.read(provider.notifier).markReported();
        _say('Thanks for the report. We’ll take a look.');
      case ReportEnd.gone:
        await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewer = ref.watch(forumViewerProvider);
    final replies = eventRepliesProvider(widget.slug, viewer);
    // A page that hears no more of its replies would not say what failed.
    ref.listen(replies.select((state) => state.failure), (_, failure) {
      if (failure != null) _onReplyFailure(failure);
    });
    final hostActions = hostActionsProvider(widget.slug, viewer, this);
    ref.listen(hostActions, (_, said) {
      if (said != null) _onHostSaid(said.text);
    });
    if (viewer != _loadedFor) {
      _loadedFor = viewer;
      // Once this build has begun to watch the new viewer's event.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_load());
      });
    }
    final detail = ref.watch(eventDetailProvider(widget.slug, viewer));
    WidgetsBinding.instance.addPostFrameCallback((_) => _tellShown());

    // Riverpod keeps the event beside the error.
    if (_isGone(detail.error)) return const _Gone();
    final zone = ref.watch(viewerZoneProvider);
    final event = detail.value;
    if (event == null || !zone.hasValue) {
      return hasFailed(detail, asked: _asked)
          ? _page(
              title: 'Event',
              body: Trouble(
                icon: null,
                title: 'This event didn’t load',
                lines: [eventErrorText(detail.error ?? '')],
                action: 'Try again',
                onAction: _refresh,
              ),
            )
          : _page(body: const _Skeleton());
    }

    final row = shownDate(event, _date);
    final over = row != null && _isOver(event, row);
    final isOff =
        event.status == EventStatus.cancelled || (row?.cancelled ?? false);
    final username = viewer == null
        ? null
        : ref.watch(
            userProfileServiceProvider.select((s) => s.value?.username),
          );
    final mayReport =
        username != null &&
        username != event.host.username &&
        !event.hasReported;
    return _page(
      actions: [
        if (row != null && !over && !isOff)
          IconButton(
            icon: const Icon(LucideIcons.calendarPlus),
            tooltip: 'Add to calendar',
            onPressed: () => _addToCalendar(event, row),
          ),
        Builder(
          builder: (button) => IconButton(
            icon: const Icon(LucideIcons.share),
            tooltip: 'Share',
            onPressed: () => _share(button),
          ),
        ),
        if (mayReport)
          PopupMenuButton<void>(
            icon: const Icon(LucideIcons.ellipsisVertical),
            tooltip: 'More',
            itemBuilder: (_) => [
              PopupMenuItem(onTap: _report, child: const Text('Report')),
            ],
          ),
        const SizedBox(width: 4),
      ],
      body: _event(
        event,
        row,
        over: over,
        viewer: viewer,
        viewerZone: zone.value,
        replies: ref.watch(replies),
        actions: hostActions,
        isHost: username != null && username == event.host.username,
        said: ref.watch(hostActions)?.text,
      ),
    );
  }

  Widget _page({
    String? title,
    List<Widget> actions = const [],
    required Widget body,
  }) => Scaffold(
    appBar: AppBar(title: title == null ? null : Text(title), actions: actions),
    body: SafeArea(
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: SingleChildScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding:
              const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.md,
              ) +
              MainShell.fabClearanceOf(context),
          child: body,
        ),
      ),
    ),
  );

  Widget _event(
    EventDetail event,
    EventDateRow? row, {
    required bool over,
    required String? viewer,
    required String? viewerZone,
    required EventRepliesState replies,
    required HostActionsProvider actions,
    required bool isHost,
    required String? said,
  }) {
    void restore(EventDateRow date) => askHostAction(
      context,
      ref,
      actions: actions,
      event: event,
      action: (act: HostAct.restore, row: date),
      shown: row,
      isHost: isHost,
    );
    final now = ref.watch(eventsClockProvider)();
    final next = event.nextDate;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (event.canEdit)
          PhotoNotice(
            actions: actions,
            // What it has said was for one account.
            key: ValueKey(viewer),
            slug: event.slug,
            hasPhoto: event.coverUrl != null,
            onNews: _toTop,
          ),
        // Whoever may not change it any more is still told so.
        if (event.canEdit || said != null) ...[
          event.canEdit
              ? HostBar(
                  event: event,
                  actions: actions,
                  row: row,
                  over: over,
                  isHost: isHost,
                  said: said,
                )
              : HostBox(said: said),
          const SizedBox(height: AppSpacing.md),
        ],
        EventCover(
          url: event.coverUrl,
          categorySlug: event.category.slug,
          height: event.coverUrl == null ? 120 : 193,
          radius: AppSpacing.rLg,
        ),
        const SizedBox(height: 18),
        _Title(event),
        const SizedBox(height: 20),
        if (row != null) ...[
          _dateFact(event, row, viewerZone),
          const SizedBox(height: 14),
        ],
        ..._places(event),
        if (row != null) ...[
          if (row.note.isNotEmpty && !row.cancelled) ...[
            EventHostNote('From the host: ${row.note}'),
            const SizedBox(height: 14),
          ],
          const SizedBox(height: 4),
          ReplyCard(
            event: event,
            row: replies.withReply(row),
            day: _day(row, event),
            over: over,
            attendees: viewer == null
                ? null
                : eventAttendeesProvider(event.slug, row.uuid, viewer),
            busy: replies.sending.containsKey(row.uuid),
            failure: replies.failureFor(row.uuid),
            nextDay: next == null || next.uuid == row.uuid
                ? null
                : _day(next, event),
            onReply: (pressed) => _reply(row, pressed),
            onRestore: row.canRestore ?? false ? () => restore(row) : null,
          ),
          const SizedBox(height: 14),
        ],
        _About(event, onLink: (uri) => _open(uri, 'Couldn’t open this link.')),
        if (row != null)
          OtherDates(
            event: event,
            shown: row.uuid,
            viewer: viewer,
            viewerZone: viewerZone,
            now: now,
            withReply: replies.withReply,
            onPick: _pick,
            onRestore: restore,
          ),
      ],
    );
  }

  Widget _dateFact(EventDetail event, EventDateRow row, String? viewerZone) {
    final (:month, :day) = dayTile(row, event, viewerZone: viewerZone);
    return Focus(
      focusNode: _dateFocus,
      includeSemantics: false,
      child: KeyedSubtree(
        key: _dateKey,
        child: EventDateFact(
          month: month,
          dayOfMonth: day,
          title: _day(row, event),
          time: timeWithZone(row, event, viewerZone: viewerZone),
          repeat: event.repeatText.isEmpty ? null : event.repeatText,
        ),
      ),
    );
  }

  /// Where it is, each with the gap below it.
  List<Widget> _places(EventDetail event) {
    final join = openableForumLink(event.onlineUrl);
    final lines = [
      event.venueName,
      event.address,
      [event.city, event.region].where((part) => part.isNotEmpty).join(', '),
    ].where((line) => line.isNotEmpty).toList();
    return [
      if (!event.isOnline && lines.isNotEmpty)
        EventPlaceFact(
          online: false,
          title: lines.first,
          lines: [if (lines.length > 1) lines.skip(1).join(', ')],
        ),
      if (event.isOnline || join != null)
        EventPlaceFact(
          online: true,
          title: event.isOnline ? 'Online' : 'Also online',
          linkText: join == null ? null : 'Open the join link (${join.host})',
          onLink: join == null
              ? null
              : () => _open(join, 'Couldn’t open this link.'),
        ),
    ].expand((fact) => [fact, const SizedBox(height: 14)]).toList();
  }
}

class _Title extends StatelessWidget {
  const _Title(this.event);

  final EventDetail event;

  @override
  Widget build(BuildContext context) {
    final ink = Theme.of(context).colorScheme.onSurface;
    final host = event.host;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            event.title,
            // An h1 this large breaks words in two.
            style:
                (textScaleOf(context) > 1.4
                        ? AppTypography.h2
                        : AppTypography.h1)
                    .copyWith(color: ink),
          ),
        ),
        const SizedBox(height: 8),
        MergeSemantics(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              Text(
                '${event.category.name}, hosted by',
                style: AppTypography.body.copyWith(color: context.canopy.ink2),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Face(username: host.username, avatarUrl: host.avatarUrl),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      host.username,
                      style: AppTypography.body.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What the host wrote, as typed, and their website. Nothing if there is
/// neither.
class _About extends StatelessWidget {
  const _About(this.event, {required this.onLink});

  final EventDetail event;
  final ValueChanged<Uri> onLink;

  @override
  Widget build(BuildContext context) {
    final paragraphs = event.description
        .split(RegExp(r'\n\s*\n'))
        .map((text) => text.trim())
        .where((text) => text.isNotEmpty);
    final website = openableForumLink(event.externalUrl);
    if (paragraphs.isEmpty && website == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const ForumSectionHeader('About'),
        for (final text in paragraphs)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              text,
              style: AppTypography.bodyLg.copyWith(color: context.canopy.ink2),
            ),
          ),
        if (website != null)
          UnderlinedButton(
            label: website.host,
            isLink: true,
            onTap: () => onLink(website),
          ),
        const SizedBox(height: 6),
      ],
    );
  }
}

class _Gone extends StatelessWidget {
  const _Gone();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Event')),
    body: SafeArea(
      child: SingleChildScrollView(
        child: Center(
          child: Column(
            children: [
              // It can take the place of an event being read.
              Semantics(
                container: true,
                liveRegion: true,
                child: const ForumEmptyState(
                  icon: LucideIcons.calendarX2,
                  title: 'Event not found',
                  body: 'It may have been removed, or the link may be wrong.',
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: ClayButton(
                  label: 'See all events',
                  variant: ClayButtonVariant.outline,
                  size: ClayButtonSize.medium,
                  wrap: true,
                  onPressed: () => context.go(AppRoutes.events),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Skeleton extends StatelessWidget {
  const _Skeleton();

  @override
  Widget build(BuildContext context) {
    final fill = context.canopy.surface3;
    Widget block(double? width, double height, double radius) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
    return Semantics(
      container: true,
      label: 'Loading event',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          block(double.infinity, 193, AppSpacing.rLg),
          const SizedBox(height: 18),
          block(260, 30, AppSpacing.rXs),
          const SizedBox(height: 12),
          block(190, 14, AppSpacing.rXs),
          const SizedBox(height: 24),
          for (var i = 0; i < 2; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Row(
                children: [
                  block(48, 48, AppSpacing.rSm),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      block(170, 16, AppSpacing.rXs),
                      block(120, 14, AppSpacing.rXs),
                    ],
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          block(double.infinity, 128, AppSpacing.rMd),
        ],
      ),
    );
  }
}
