import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/routing/main_shell.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/green_thumb_extension.dart';
import '../../services/auth_service.dart';
import '../../shared/widgets/canopy_surfaces.dart';
import '../forum/providers/forum_providers.dart';
import '../my_plants/data/my_plants_mirror.dart';
import '../my_plants/data/my_plants_view.dart';
import '../my_plants/data/pending_actions.dart';
import '../my_plants/widgets/day_rollover.dart';
import '../my_plants/widgets/rejection_snack_bars.dart';
import '../onboarding/onboarding_checklist_card.dart';
import '../scan/scan_job_api.dart';
import 'home_keys.dart';
import 'home_motion.dart';
import 'home_providers.dart';
import 'home_today.dart';
import 'widgets/check_row.dart';
import 'widgets/due_pager.dart';
import 'widgets/health_card.dart';
import 'widgets/home_header.dart';
import 'widgets/home_headline.dart';
import 'widgets/home_skeleton.dart';
import 'widgets/new_user_card.dart';
import 'widgets/next_up_pager.dart';
import 'widgets/reading_section.dart';
import 'widgets/week_list.dart';

/// The Home tab, "Today": built from the user's own plants. What is due
/// today, a plant that needs a look, this week, and something to read. A
/// visitor with no plants gets one card that starts their first scan.
///
/// The shell's Identify button floats over every tab, so this screen has no
/// button of its own in that corner.
class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key, this.now});

  /// The clock; `myPlantsClockProvider` when null.
  final DateTime Function()? now;

  static const checkPlantKey = homeCheckPlantKey;
  static const justIdentifyKey = homeJustIdentifyKey;

  /// How long an empty cached snapshot is treated as "still loading" before
  /// Home takes it to mean the user has no plants.
  static const emptyCacheWait = Duration(seconds: 3);

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with RejectionSnackBars, DayRollover {
  late final AppLifecycleListener _lifecycle;
  Timer? _emptyCacheTimer;
  bool _emptyCacheTimedOut = false;

  /// The server has answered for this user, so an empty list is a fact and
  /// a later cached copy of it (the signal dropped) is not "still loading".
  bool _serverAnswered = false;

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
    _lifecycle = AppLifecycleListener(onResume: _refreshReading);
    ref.listenManual(currentUserIdProvider, (_, _) => _serverAnswered = false);
    ref.listenManual(myPlantsViewProvider, (_, view) {
      if (view.loaded && !view.isFromCache) _serverAnswered = true;
    }, fireImmediately: true);
    ref.listenManual(
      myPlantsViewProvider.select(
        (v) => v.loaded && v.plants.isEmpty && v.isFromCache && v.error == null,
      ),
      (_, waiting) => _onEmptyCache(waiting),
      fireImmediately: true,
    );
  }

  @override
  void dispose() {
    _emptyCacheTimer?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  /// A returning user's first snapshot on a new phone is an empty cache
  /// read. Wait for the server before calling them a new user, but not for
  /// ever: offline, the server answer never comes.
  void _onEmptyCache(bool waiting) {
    _emptyCacheTimer?.cancel();
    _emptyCacheTimer = null;
    if (_emptyCacheTimedOut) {
      // Runs from initState too, where there is nothing to rebuild yet.
      if (mounted) {
        setState(() => _emptyCacheTimedOut = false);
      } else {
        _emptyCacheTimedOut = false;
      }
    }
    if (!waiting) return;
    _emptyCacheTimer = Timer(HomePage.emptyCacheWait, () {
      if (mounted) setState(() => _emptyCacheTimedOut = true);
    });
  }

  /// Fetches the post and the thread again. The plants need no refresh:
  /// they are a live stream.
  void _refreshReading() {
    if (!mounted) return;
    ref.invalidate(homeLatestPostProvider);
    ref.invalidate(homeRecentTopicsProvider);
  }

  Future<void> _onPullToRefresh() async {
    _refreshReading();
    ref.invalidate(scanAllowanceProvider);
    try {
      await Future.wait([
        ref.read(homeLatestPostProvider.future),
        ref.read(homeThreadProvider.future),
      ]).timeout(const Duration(seconds: 8));
    } catch (_) {
      // Both resolve to null on failure; a slow network just ends the spin.
    }
  }

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final uid = ref.watch(currentUserIdProvider);
    final view = ref.watch(myPlantsViewProvider);
    final kind = homeScreenKind(
      uid: uid,
      view: view,
      emptyCacheTimedOut: _emptyCacheTimedOut || _serverAnswered,
    );
    final still = MediaQuery.disableAnimationsOf(context);

    return Scaffold(
      backgroundColor: homeGround(context),
      // CanopyGround wraps the SCROLLER, not the scrolled content: inside a
      // scroll view its glow would be as tall as the content and scroll away.
      body: CanopyGround(
        child: SafeArea(
          child: RefreshIndicator(
            onRefresh: _onPullToRefresh,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding:
                  EdgeInsets.fromLTRB(
                    ext.padScreen,
                    ext.padScreen,
                    ext.padScreen,
                    ext.padScreen * 2,
                  ) +
                  MainShell.fabClearanceOf(context),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  HomeHeader(now: widget.now),
                  // Tight: the header ends in the date over the headline.
                  const SizedBox(height: 6),
                  AnimatedSwitcher(
                    duration: still ? Duration.zero : homeFade,
                    switchInCurve: homeCurve,
                    switchOutCurve: homeCurve,
                    // Top-aligned: the default centres a short screen
                    // against a tall one mid-fade.
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.topCenter,
                      children: [...previous, ?current],
                    ),
                    child: KeyedSubtree(
                      key: ValueKey(kind),
                      child: switch (kind) {
                        HomeScreenKind.today => _Today(view: view, now: _now()),
                        HomeScreenKind.newUser => _NewUser(
                          signedIn: uid != null,
                        ),
                        HomeScreenKind.loading => const _WithoutPlants(
                          HomeSkeleton(),
                        ),
                        HomeScreenKind.loadError => _WithoutPlants(
                          _Message(
                            icon: LucideIcons.cloudOff,
                            title: "Couldn't load your plants",
                            action: 'Try again',
                            onAction: uid == null
                                ? null
                                : () => ref.invalidate(
                                    myPlantsMirrorProvider(uid),
                                  ),
                          ),
                        ),
                        // firestore.rules refuse a sign-in whose email is
                        // not verified, so "try again" would be no help.
                        HomeScreenKind.verifyEmail => const _WithoutPlants(
                          _Message(
                            icon: LucideIcons.mailCheck,
                            title: 'Verify your email to see your plants',
                            body:
                                'Open the link we emailed you, then finish '
                                'signing in.',
                          ),
                        ),
                      },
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

/// Today's sections. One that has nothing to show is left out, gap and all.
class _Today extends ConsumerWidget {
  const _Today({required this.view, required this.now});

  final MyPlantsView view;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = plantNeedingLook(view.plants);
    final next = homeNextUp(view);
    final week = weekRows(view, now, except: next);
    final sections = <Widget>[
      HomeHeadline(
        title: homeHeadline(
          view,
          displayName: ref.watch(homeDisplayNameProvider),
        ),
        standfirst: homeStandfirst(view),
      ),
      // The hero: what is due, or on a quiet day what comes next.
      if (view.dueToday.isNotEmpty)
        DuePager(due: view.dueToday, now: now)
      else if (next != null)
        NextUpPager(items: homeUpNext(view), now: now),
      const CheckRow(),
      if (look != null) HealthCard(plant: look.plant, others: look.others),
      if (week.isNotEmpty) WeekList(rows: week),
      const ReadingSection(),
    ];
    return _Sections(sections);
  }
}

/// Today while the plants are loading or could not be read: [top] stands in
/// for the plant sections; reading and the scan controls stay reachable.
class _WithoutPlants extends StatelessWidget {
  const _WithoutPlants(this.top);

  final Widget top;

  @override
  Widget build(BuildContext context) =>
      _Sections([top, const CheckRow(), const ReadingSection()]);
}

class _NewUser extends StatelessWidget {
  const _NewUser({required this.signedIn});

  final bool signedIn;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const HomeHeadline(
          title: "Let's meet your first plant.",
          standfirst:
              "Take one photo. We'll name it, check its health and set up "
              'its care.',
        ),
        SizedBox(height: ext.gapY * 2),
        const NewUserCard(),
        SizedBox(height: ext.gapY * 2),
        // Signed in and not yet done or dismissed; otherwise no space.
        if (signedIn) const OnboardingChecklistCard(),
        SizedBox(height: ext.gapY),
        const ReadingSection(),
      ],
    );
  }
}

class _Sections extends StatelessWidget {
  const _Sections(this.children);

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final gap = context.canopy.gapY * 3;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, child) in children.indexed) ...[
          if (i > 0) SizedBox(height: gap),
          child,
        ],
      ],
    );
  }
}

/// A plants-could-not-load message, in place of the sections.
class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.title,
    this.body,
    this.action,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String? body;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final ext = context.canopy;
    final body = this.body;
    final action = this.action;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: ext.gapY * 3),
      child: Column(
        children: [
          Icon(icon, size: 32, color: ext.ink2),
          SizedBox(height: ext.gapY),
          Text(
            title,
            textAlign: TextAlign.center,
            style: AppTypography.h3.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          if (body != null) ...[
            const SizedBox(height: 6),
            Text(
              body,
              textAlign: TextAlign.center,
              style: AppTypography.body.copyWith(color: ext.ink2),
            ),
          ],
          if (action != null) ...[
            SizedBox(height: ext.gapY),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 48),
                shape: const StadiumBorder(),
              ),
              onPressed: onAction,
              child: Text(action),
            ),
          ],
        ],
      ),
    );
  }
}
