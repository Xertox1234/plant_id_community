import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/core/routing/main_shell.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/screens/events_screen.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/events_clock.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/events/widgets/event_card.dart';
import 'package:plant_community_mobile/features/events/widgets/event_cover.dart';
import 'package:plant_community_mobile/features/events/widgets/event_day.dart';
import 'package:plant_community_mobile/features/events/widgets/event_parts.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/services/user_profile_service.dart';

import '../forum/support/forum_test_support.dart';
import 'support/event_builders.dart';
import 'support/fake_events_api.dart';
import 'support/phone_matrix.dart';

class _Viewer extends Notifier<String?> {
  _Viewer(this._first);
  final String? _first;

  @override
  String? build() => _first;

  void set(String? viewer) => state = viewer;
}

// Refusals: they are not retried, so no timer outlives the test.
const _down = EventFailure(
  FailureKind.refused,
  'Check your connection and try again.',
);

const _options = EventOptions(
  categories: [
    EventCategory(slug: 'farmers-market', name: 'Farmers market'),
    EventCategory(slug: 'market', name: 'Market'),
    EventCategory(slug: 'store-promo', name: 'Store promo'),
    EventCategory(slug: 'other', name: 'Other'),
  ],
  cities: [
    EventCity(key: 'CA|AB|calgary', label: 'Calgary, AB'),
    EventCity(key: 'CA|AB|red deer', label: 'Red Deer, AB'),
  ],
);

EventOptions _optionsFor({bool canCreate = false, bool hasHosted = false}) =>
    EventOptions(
      canCreate: canCreate,
      hasHosted: hasHosted,
      categories: _options.categories,
      cities: _options.cities,
    );

final _sale = aMockCard(
  'sale',
  title: 'Holiday sale: 30% off all houseplants',
  category: 'store-promo',
  start: '2026-12-20T00:00',
  end: '2027-01-04T00:00',
  allDay: true,
  city: 'Edmonton',
  venue: 'Fern & Fable',
  host: 'fern_and_fable',
  attending: 41,
);

DateCard _river(
  String day, {
  String? uuid,
  String note = '',
  bool cancelled = false,
  Reply? myReply,
  int attending = 18,
}) => aMockCard(
  uuid ?? 'river-$day',
  slug: 'riverside',
  title: 'Riverside Farmers Market',
  category: 'farmers-market',
  start: '${day}T09:00',
  end: '${day}T15:00',
  venue: 'Riverside Community Hall',
  host: 'riverside_market',
  note: note,
  cancelled: cancelled,
  myReply: myReply,
  attending: attending,
);

final _swap = aMockCard(
  'swap',
  title: 'Cutting swap',
  category: 'other',
  start: '2026-12-26T13:00',
  end: '2026-12-26T15:00',
  venue: 'Millwood Library, Room 2',
  host: 'pothos_pete',
  attending: 12,
);

final _aroid = aMockCard(
  'aroid',
  title: 'Rare aroid market',
  category: 'market',
  start: '2027-01-09T10:00',
  end: '2027-01-09T14:00',
  city: 'Red Deer',
  venue: 'Station Hall',
  host: 'mossy_window',
  attending: 23,
);

/// The mockup's list.
List<DateCard> _mockRows({Reply? river}) => [
  _sale,
  _river(
    '2026-12-26',
    note: 'Indoors today',
    myReply: river,
    attending: river == null ? 18 : 19,
  ),
  _swap,
  aMockCard(
    'talk',
    title: 'Winter light for houseplants: live Q&A',
    category: 'other',
    start: '2026-12-28T19:00',
    end: '2026-12-28T20:00',
    online: true,
    host: 'leaf_ledger',
    attending: 26,
  ),
  _river('2027-01-02', cancelled: true, note: 'Hall closed for New Year'),
  _river('2027-01-09', attending: 11),
  _aroid,
];

/// The Events tab beside another tab, with an event page above it: tabs stay
/// mounted, as in the app.
class _App {
  _App({
    String? viewer = 'amy',
    EventOptions options = _options,
    this.at = '/events',
    this.inShell = false,
  }) {
    api.optionsResult = options;
    container = ProviderContainer(
      overrides: [
        eventsApiProvider.overrideWithValue(api),
        forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
        _viewer.overrideWith(() => _Viewer(viewer)),
        viewerZoneProvider.overrideWith((ref) async => 'America/Edmonton'),
        eventsClockProvider.overrideWithValue(() => now),
        userProfileServiceProvider.overrideWith(
          () => FakeUserProfileService(username: 'mossy_window'),
        ),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(router.dispose);
  }

  static final _viewer = NotifierProvider<_Viewer, String?>(
    () => _Viewer(null),
  );

  /// Friday, December 25, noon in Alberta.
  DateTime now = DateTime.utc(2026, 12, 25, 18);

  final api = FakeEventsApi();
  late final ProviderContainer container;

  /// Where the app opens.
  final String at;

  /// Whether the tabs are in the app's own [MainShell].
  final bool inShell;

  static StatefulShellBranch _tab(String path) => StatefulShellBranch(
    routes: [GoRoute(path: path, builder: (_, _) => Text('Tab $path'))],
  );

  late final router = GoRouter(
    initialLocation: at,
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (_, state, shell) => inShell
            ? MainShell(navigationShell: shell, location: state.uri.path)
            : shell,
        branches: [
          _tab('/home'),
          _tab('/plants'),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/events',
                builder: (_, _) => const EventsScreen(),
                routes: [
                  GoRoute(
                    path: ':slug',
                    builder: (_, state) => Text('Page: ${state.uri}'),
                  ),
                ],
              ),
            ],
          ),
          _tab('/other'),
          _tab('/profile'),
        ],
      ),
    ],
  );

  void signIn(String? viewer) => container.read(_viewer.notifier).set(viewer);

  void rows(List<DateCard> rows, {String? next}) =>
      api.listResult = CursorPage(items: rows, next: next);

  List<EventFilters> get asked => [
    for (final call in api.callsTo('list')) call.args.single! as EventFilters,
  ];
}

const _settle = Duration(milliseconds: 400);

Future<void> _pump(
  WidgetTester tester,
  _App app, {
  TestPhone phone = usualPhone,
  double height = 852,
  double bottomInset = 0,
}) async {
  tester.view.physicalSize = Size(phone.width, height);
  tester.view.devicePixelRatio = 1;
  tester.view.padding = FakeViewPadding(bottom: bottomInset);
  tester.view.viewPadding = FakeViewPadding(bottom: bottomInset);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: app.container,
      child: MaterialApp.router(
        theme: AppTheme.build(phone.brightness, AppDensity.cozy),
        routerConfig: app.router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(phone.scale)),
          child: child ?? const SizedBox.shrink(),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(_settle);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pump();
  await tester.pump(_settle);
}

Finder _pill(String label) => find.widgetWithText(Pill, label);

/// The categories are off to the right of a phone's screen.
Future<void> _tapPill(WidgetTester tester, String label) async {
  await tester.ensureVisible(_pill(label));
  await tester.pump();
  await _tap(tester, _pill(label));
}

/// The day headings on screen, top to bottom.
List<String> _days(WidgetTester tester) => [
  for (final day in tester.widgetList<EventDay>(find.byType(EventDay)))
    day.weekday.isEmpty ? day.title : '${day.title} ${day.weekday}',
];

List<String> _titlesUnder(WidgetTester tester, String day) => [
  for (final card in tester.widgetList<EventCard>(
    find.descendant(
      of: find.byWidgetPredicate((w) => w is EventDay && w.title == day),
      matching: find.byType(EventCard),
    ),
  ))
    card.card.event.title,
];

/// Tall enough to build every row at once.
const _tall = 2600.0;

void main() {
  setUpAll(loadAppFonts);

  group('the mockups', () {
    testWidgets('list', (tester) async {
      final app = _App(options: _optionsFor(canCreate: true));
      app.rows(_mockRows(river: Reply.attending));
      await _pump(tester, app, height: _tall);

      expect(find.widgetWithText(AppBar, 'Events'), findsOneWidget);
      expect(find.text('Upcoming'), findsOneWidget);
      expect(find.text('Past'), findsOneWidget);
      expect(
        [for (final p in tester.widgetList<Pill>(find.byType(Pill))) p.label],
        [
          'All cities',
          'Attending',
          'Hosting',
          'Farmers market',
          'Market',
          'Store promo',
          'Other',
        ],
      );
      expect(_days(tester), [
        'Happening now',
        'Dec 26 Saturday',
        'Dec 28 Monday',
        'Jan 2, 2027 Saturday',
        'Jan 9, 2027 Saturday',
      ]);
      expect(find.text('Until Jan 3'), findsOneWidget);
      expect(find.text('Edmonton, AB · Fern & Fable'), findsOneWidget);
      expect(find.text('fern_and_fable'), findsOneWidget);
      expect(find.text('41 attending'), findsOneWidget);
      expect(find.text('9:00 AM · Indoors today'), findsOneWidget);
      expect(find.text('19 attending'), findsOneWidget);
      expect(find.text('7:00 PM your time'), findsOneWidget);
      expect(find.text('Online'), findsOneWidget);
      expect(find.text('Cancelled'), findsOneWidget);
      expect(find.text('Hall closed for New Year'), findsOneWidget);

      // Only the viewer's own reply and their own event have a badge.
      Finder inCard(String uuid, String text) => find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is EventCard && w.card.uuid == uuid,
        ),
        matching: find.text(text),
      );
      expect(inCard('river-2026-12-26', 'Attending'), findsOneWidget);
      expect(inCard('swap', 'Attending'), findsNothing);
      expect(inCard('aroid', 'Hosting'), findsOneWidget);
      expect(inCard('swap', 'Hosting'), findsNothing);

      // One button in the corner.
      expect(find.byTooltip('Check a plant'), findsNothing);
      expect(find.textContaining('premium'), findsNothing);
      await _tap(tester, find.text('Create event'));
      expect(find.text('Page: /events/new'), findsOneWidget);
    });

    testWidgets('list-member', (tester) async {
      final app = _App();
      app.rows(_mockRows());
      await _pump(tester, app);
      expect(_pill('Attending'), findsOneWidget);
      expect(_pill('Hosting'), findsNothing);
      expect(find.byTooltip('Check a plant'), findsOneWidget);
      expect(find.text('Create event'), findsNothing);
      final note = find.text(
        'Want to list a market or a sale? Hosting events comes with a premium '
        'account.',
      );
      expect(
        tester.getTopLeft(note).dy,
        lessThan(tester.getTopLeft(find.byType(EventDay).first).dy),
      );
    });

    testWidgets('the plant check stays until who may host is known', (
      tester,
    ) async {
      final app = _App(options: _optionsFor(canCreate: true));
      app.rows(_mockRows());
      final options = app.api.hold('options');
      await _pump(tester, app);
      expect(find.byTooltip('Check a plant'), findsOneWidget);
      expect(find.textContaining('premium'), findsNothing);
      options.complete();
      await tester.pump();
      await tester.pump(_settle);
      expect(find.byTooltip('Check a plant'), findsNothing);
      expect(find.text('Create event'), findsOneWidget);
    });

    testWidgets('list-member who has hosted keeps Hosting', (tester) async {
      await _pump(tester, _App(options: _optionsFor(hasHosted: true)));
      expect(_pill('Hosting'), findsOneWidget);
    });

    testWidgets('list-out', (tester) async {
      final app = _App(viewer: null);
      app.rows(_mockRows());
      await _pump(tester, app);
      expect(_pill('All cities'), findsOneWidget);
      expect(_pill('Farmers market'), findsOneWidget);
      expect(_pill('Attending'), findsNothing);
      expect(_pill('Hosting'), findsNothing);
      expect(find.text('Until Jan 3'), findsOneWidget);
      expect(find.byTooltip('Check a plant'), findsOneWidget);
      expect(find.textContaining('premium'), findsNothing);
    });

    testWidgets('list-city', (tester) async {
      final app = _App();
      app.rows(_mockRows());
      await _pump(tester, app);
      await _tap(tester, _pill('All cities'));
      expect(find.text('City'), findsOneWidget);
      expect(find.text('Calgary, AB'), findsOneWidget);
      await _tap(tester, find.text('Red Deer, AB'));

      expect(find.text('City'), findsNothing);
      expect(app.asked.last, const EventFilters(city: 'CA|AB|red deer'));
      expect(tester.widget<Pill>(_pill('Red Deer, AB')).on, isTrue);

      // Closed without a choice, it changes nothing.
      await _tap(tester, _pill('Red Deer, AB'));
      await tester.tapAt(const Offset(200, 20));
      await tester.pump();
      await tester.pump(_settle);
      expect(find.text('City'), findsNothing);
      expect(_pill('Red Deer, AB'), findsOneWidget);

      await _tap(tester, _pill('Red Deer, AB'));
      await _tap(tester, find.text('All cities'));
      expect(app.asked.last, const EventFilters());
    });

    testWidgets('list-attending', (tester) async {
      final app = _App();
      await _pump(tester, app);
      app.rows([_river('2026-12-26', myReply: Reply.attending, attending: 19)]);
      await _tap(tester, _pill('Attending'));
      expect(app.asked.last, const EventFilters(mine: MineFilter.attending));
      expect(tester.widget<Pill>(_pill('Attending')).on, isTrue);
      expect(_days(tester), ['Dec 26 Saturday']);
      expect(find.text('19 attending'), findsOneWidget);
    });

    testWidgets('list-past', (tester) async {
      final app = _App();
      await _pump(tester, app);
      app.rows([_river('2026-12-19', attending: 22), _river('2026-12-12')]);
      await _tap(tester, find.text('Past'));
      expect(app.asked.last, const EventFilters(when: EventsWhen.past));
      expect(_days(tester), ['Dec 19 Saturday', 'Dec 12 Saturday']);
      expect(find.text('22 attending'), findsOneWidget);
    });

    testWidgets('list-loading', (tester) async {
      final app = _App();
      final gate = app.api.hold('list');
      await _pump(tester, app);
      final handle = tester.ensureSemantics();
      expect(find.bySemanticsLabel('Loading events'), findsOneWidget);
      handle.dispose();
      expect(find.byType(EventCard), findsNothing);
      expect(find.text('No events coming up'), findsNothing);

      app.rows([_swap]);
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byType(EventCard), findsOneWidget);
    });

    testWidgets('list-none', (tester) async {
      await _pump(tester, _App());
      expect(find.text('No events coming up'), findsOneWidget);
      expect(
        find.text('Markets, plant swaps and store sales show up here.'),
        findsOneWidget,
      );
      expect(find.text('Clear filters'), findsNothing);
    });

    testWidgets('list-nomatch', (tester) async {
      final app = _App();
      await _pump(tester, app);
      await _tapPill(tester, 'Market');
      expect(find.text('No events match'), findsOneWidget);
      expect(
        find.text(
          'Try another city or clear the filters to see everything coming up.',
        ),
        findsOneWidget,
      );
      expect(find.text('Clear filters'), findsOneWidget);
    });

    testWidgets('list-error', (tester) async {
      final app = _App();
      app.api.failures['list'] = _down;
      await _pump(tester, app);
      expect(find.text('Events didn’t load'), findsOneWidget);
      expect(find.text('Check your connection and try again.'), findsOneWidget);
      // The filters stay.
      expect(_pill('Attending'), findsOneWidget);

      app.api.failures.clear();
      app.rows([_swap]);
      final gate = app.api.hold('list');
      await _tap(tester, find.text('Try again'));
      expect(find.text('Events didn’t load'), findsNothing);
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('Cutting swap'), findsOneWidget);
    });
  });

  testWidgets('a failure being retried stays on screen', (tester) async {
    final app = _App();
    app.api.failures['list'] = const EventFailure(FailureKind.offline, 'Off.');
    await _pump(tester, app);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Events didn’t load'), findsOneWidget);
    }
    app.api.failures.clear();
    app.rows([_swap]);
    await tester.pump(const Duration(seconds: 10));
    await tester.pump();
    expect(find.text('Cutting swap'), findsOneWidget);
  });

  testWidgets('trying again while offline shows that it does', (tester) async {
    const offline = EventFailure(FailureKind.offline, 'Off.');
    final app = _App();
    app.api.failures['list'] = offline;
    await _pump(tester, app);
    for (final works in [false, true]) {
      final gate = app.api.hold('list');
      await tester.tap(find.text('Try again'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Events didn’t load'), findsNothing);
      if (works) {
        app.api.failures.clear();
        app.rows([_swap]);
      }
      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(
        find.text(works ? 'Cutting swap' : 'Events didn’t load'),
        findsOneWidget,
      );
    }
  });

  testWidgets('so does trying the cities again', (tester) async {
    const offline = EventFailure(FailureKind.offline, 'Off.');
    final app = _App();
    app.api.failures['options'] = offline;
    await _pump(tester, app);
    await _tap(tester, _pill('All cities'));
    expect(find.text('Cities didn’t load'), findsOneWidget);
    app.api.failures.clear();
    final gate = app.api.hold('options');
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Cities didn’t load'), findsNothing);
    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Calgary, AB'), findsOneWidget);
  });

  group('empty lists say why', () {
    for (final (shown, mine, title, body) in [
      (
        EventsWhen.past,
        null,
        'No past events',
        'Events move here once they are over.',
      ),
      (
        EventsWhen.upcoming,
        MineFilter.attending,
        'You’re not attending anything yet',
        'Events you say you’re attending show up here.',
      ),
      (
        EventsWhen.past,
        MineFilter.attending,
        'No past events you attended',
        'Events you went to are kept here.',
      ),
      (
        EventsWhen.upcoming,
        MineFilter.hosting,
        'You have no events coming up',
        'Events you host show up here.',
      ),
      (
        EventsWhen.past,
        MineFilter.hosting,
        'No past events you hosted',
        'Your events move here once they are over.',
      ),
    ]) {
      testWidgets('$shown $mine', (tester) async {
        final app = _App(options: _optionsFor(canCreate: true));
        await _pump(tester, app);
        if (shown == EventsWhen.past) await _tap(tester, find.text('Past'));
        if (mine == MineFilter.attending) await _tapPill(tester, 'Attending');
        if (mine == MineFilter.hosting) await _tapPill(tester, 'Hosting');
        expect(find.text(title), findsOneWidget);
        expect(find.text(body), findsOneWidget);
      });
    }

    testWidgets('past with a category', (tester) async {
      await _pump(tester, _App());
      await _tap(tester, find.text('Past'));
      await _tapPill(tester, 'Market');
      expect(
        find.text(
          'Try another city or clear the filters to see every past event.',
        ),
        findsOneWidget,
      );
    });
  });

  group('days', () {
    testWidgets('an_event_across_new_year_is_happening_now', (tester) async {
      final app = _App()..now = DateTime.utc(2027, 1, 1, 18);
      app.rows([_sale, _river('2027-01-02')]);
      await _pump(tester, app);
      expect(_days(tester), ['Happening now', 'Jan 2 Saturday']);
      expect(_titlesUnder(tester, 'Happening now'), [_sale.event.title]);
      expect(find.text('Until Jan 3'), findsOneWidget);
    });

    testWidgets('an_overnight_party_stays_under_its_day', (tester) async {
      // 11 PM: the party is on, and ends tomorrow.
      final app = _App()..now = DateTime.utc(2026, 12, 27, 5);
      app.rows([
        aMockCard(
          'party',
          title: 'Night market',
          start: '2026-12-26T20:00',
          end: '2026-12-27T02:00',
        ),
      ]);
      await _pump(tester, app);
      expect(_days(tester), ['Dec 26 Saturday']);
      expect(find.text('8:00 PM'), findsOneWidget);
    });

    testWidgets('a day’s rows go by time, newest first under Past', (
      tester,
    ) async {
      final app = _App();
      app.rows([_swap, _river('2026-12-26')]);
      await _pump(tester, app);
      expect(_titlesUnder(tester, 'Dec 26'), [
        'Riverside Farmers Market',
        'Cutting swap',
      ]);

      app.now = DateTime.utc(2026, 12, 30);
      await _tap(tester, find.text('Past'));
      expect(_titlesUnder(tester, 'Dec 26'), [
        'Cutting swap',
        'Riverside Farmers Market',
      ]);
    });

    testWidgets('an event that ends while the list is open goes', (
      tester,
    ) async {
      final app = _App();
      app.rows([_sale, _aroid]);
      await _pump(tester, app);
      expect(_days(tester), ['Happening now', 'Jan 9, 2027 Saturday']);
      // Drawn again by something else, with nothing reread.
      app.now = DateTime.utc(2027, 1, 5);
      app.api.failures['list'] = _down;
      app.container.invalidate(viewerZoneProvider);
      await tester.pump();
      await tester.pump();
      expect(_days(tester), ['Jan 9 Saturday']);
    });

    testWidgets('with every row over, the next page still loads', (
      tester,
    ) async {
      final app = _App()..now = DateTime.utc(2027, 1, 5);
      app.rows([_sale], next: 'p2');
      app.api.pages['p2'] = CursorPage(items: [_aroid]);
      await _pump(tester, app);
      expect(_days(tester), ['Jan 9 Saturday']);
    });

    testWidgets('with every row over and no more, it is empty', (tester) async {
      final app = _App()..now = DateTime.utc(2027, 1, 5);
      app.rows([_sale]);
      await _pump(tester, app);
      expect(find.byType(EventDay), findsNothing);
      expect(find.text('No events coming up'), findsOneWidget);
      await _tap(tester, find.text('Past'));
      expect(_days(tester), ['Dec 20, 2026 Sunday']);
    });

    testWidgets('past events are never happening now', (tester) async {
      final app = _App();
      app.rows([_sale]);
      await _pump(tester, app);
      await _tap(tester, find.text('Past'));
      expect(_days(tester), ['Dec 20 Sunday']);
    });

    testWidgets('each is a heading', (tester) async {
      final app = _App();
      app.rows([_swap]);
      await _pump(tester, app);
      final handle = tester.ensureSemantics();
      expect(
        tester.getSemantics(find.bySemanticsLabel('Dec 26, Saturday')),
        isSemantics(isHeader: true),
      );
      handle.dispose();
    });
  });

  group('filters', () {
    testWidgets('filters_send_the_right_request', (tester) async {
      final app = _App(options: _optionsFor(canCreate: true));
      await _pump(tester, app);
      expect(app.asked, [const EventFilters()]);

      await _tapPill(tester, 'Hosting');
      expect(app.asked.last, const EventFilters(mine: MineFilter.hosting));
      // One of the two at a time.
      await _tapPill(tester, 'Attending');
      expect(app.asked.last, const EventFilters(mine: MineFilter.attending));
      await _tapPill(tester, 'Store promo');
      await _tap(tester, find.text('Past'));
      await tester.ensureVisible(_pill('All cities'));
      await tester.pump();
      await _tap(tester, _pill('All cities'));
      await _tap(tester, find.text('Calgary, AB'));
      expect(
        app.asked.last,
        const EventFilters(
          when: EventsWhen.past,
          mine: MineFilter.attending,
          category: 'store-promo',
          city: 'CA|AB|calgary',
        ),
      );

      // Pressed again, a filter goes.
      await _tapPill(tester, 'Attending');
      await _tapPill(tester, 'Store promo');
      expect(
        app.asked.last,
        const EventFilters(when: EventsWhen.past, city: 'CA|AB|calgary'),
      );
    });

    testWidgets('clear_filters_resets_all_of_them', (tester) async {
      final app = _App();
      await _pump(tester, app);
      await _tapPill(tester, 'Attending');
      await _tapPill(tester, 'Market');
      await tester.ensureVisible(_pill('All cities'));
      await tester.pump();
      await _tap(tester, _pill('All cities'));
      await _tap(tester, find.text('Calgary, AB'));
      final before = app.asked.length;
      await _tap(tester, find.text('Clear filters'));
      expect(app.asked.skip(before), [const EventFilters()]);
      expect(
        tester.widgetList<Pill>(find.byType(Pill)).where((p) => p.on),
        isEmpty,
      );
      expect(_pill('All cities'), findsOneWidget);
    });

    testWidgets('stay for the member, not for the next one', (tester) async {
      final app = _App();
      await _pump(tester, app);
      await _tapPill(tester, 'Attending');
      app.router.go('/other');
      await tester.pump();
      await tester.pump(_settle);
      expect(find.byType(EventsScreen), findsNothing);
      app.router.go('/events');
      await tester.pump();
      await tester.pump(_settle);
      expect(tester.widget<Pill>(_pill('Attending')).on, isTrue);

      // Not even with the screen gone meanwhile.
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, app);
      expect(tester.widget<Pill>(_pill('Attending')).on, isTrue);

      app.signIn('bob');
      await tester.pump();
      await tester.pump(_settle);
      expect(tester.widget<Pill>(_pill('Attending')).on, isFalse);
      expect(app.asked.last, const EventFilters());
    });

    group('of a new viewer', () {
      const chosen = EventFilters(
        when: EventsWhen.past,
        category: 'market',
        city: 'CA|AB|calgary',
      );

      Future<_App> choose(
        WidgetTester tester,
        EventFilters filters, {
        required String? viewer,
      }) async {
        final app = _App(viewer: viewer);
        await _pump(tester, app);
        app.container.read(eventsFilterProvider.notifier).set(filters);
        await tester.pump();
        await tester.pump(_settle);
        expect(app.asked.last, filters);
        return app;
      }

      Future<void> signIn(WidgetTester tester, _App app, String? viewer) async {
        app.signIn(viewer);
        await tester.pump();
        await tester.pump(_settle);
      }

      testWidgets('stay on signing in', (tester) async {
        final app = await choose(tester, chosen, viewer: null);
        await signIn(tester, app, 'amy');
        expect(app.container.read(eventsFilterProvider), chosen);
        expect(app.asked, [const EventFilters(), chosen, chosen]);
        // And go with the account.
        await signIn(tester, app, null);
        expect(app.asked.last, const EventFilters());
      });

      testWidgets('are cleared on signing out', (tester) async {
        final app = await choose(tester, chosen, viewer: 'amy');
        await signIn(tester, app, null);
        expect(app.asked.last, const EventFilters());
        await signIn(tester, app, 'amy');
        expect(app.asked.last, const EventFilters());
      });

      testWidgets('are cleared for another account', (tester) async {
        final app = await choose(tester, chosen, viewer: 'amy');
        await signIn(tester, app, 'bob');
        expect(app.asked.last, const EventFilters());
      });

      testWidgets('are never the personal ones', (tester) async {
        for (final mine in MineFilter.values) {
          final app = await choose(
            tester,
            EventFilters(city: 'CA|AB|calgary', mine: mine),
            viewer: null,
          );
          await signIn(tester, app, 'amy');
          expect(app.asked.last, const EventFilters(city: 'CA|AB|calgary'));
          await tester.pumpWidget(const SizedBox());
        }
      });
    });

    testWidgets('a city picked as the session ends brings nothing back', (
      tester,
    ) async {
      final app = _App();
      await _pump(tester, app);
      await _tapPill(tester, 'Attending');
      await tester.ensureVisible(_pill('All cities'));
      await tester.pump();
      await _tap(tester, _pill('All cities'));
      app.signIn(null);
      // The sheet is still there: no frame has gone by.
      await _tap(tester, find.text('Calgary, AB'));
      expect(app.asked.last, const EventFilters());
      expect(app.container.read(eventsFilterProvider), const EventFilters());
    });

    testWidgets('the city sheet closes for a new viewer', (tester) async {
      final app = _App();
      await _pump(tester, app);
      await _tap(tester, _pill('All cities'));
      app.signIn('bob');
      await tester.pump();
      await tester.pump(_settle);
      expect(find.text('City'), findsNothing);
      expect(find.byType(EventsScreen), findsOneWidget);
    });

    testWidgets('a city is added to the filters as they are now', (
      tester,
    ) async {
      final app = _App();
      await _pump(tester, app);
      await _tap(tester, _pill('All cities'));
      app.container
          .read(eventsFilterProvider.notifier)
          .set(const EventFilters(category: 'market'));
      await _tap(tester, find.text('Calgary, AB'));
      expect(
        app.asked.last,
        const EventFilters(category: 'market', city: 'CA|AB|calgary'),
      );
    });

    testWidgets('a chosen one the options no longer list can be taken off', (
      tester,
    ) async {
      final app = _App();
      app.container
          .read(eventsFilterProvider.notifier)
          .set(const EventFilters(category: 'workshop', city: 'CA|AB|banff'));
      await _pump(tester, app);
      expect(_pill('Selected city'), findsOneWidget);
      await _tapPill(tester, 'Selected category');
      expect(app.asked.last, const EventFilters(city: 'CA|AB|banff'));
      expect(_pill('Selected category'), findsNothing);
    });

    testWidgets('one the server refuses reads as no match', (tester) async {
      final app = _App();
      await _pump(tester, app);
      app.api.failures['list'] = const EventFailure(
        FailureKind.refused,
        'Unknown category.',
        status: 400,
      );
      await _tapPill(tester, 'Market');
      expect(find.text('No events match'), findsOneWidget);
      app.api.failures.clear();
      await _tap(tester, find.text('Clear filters'));
      expect(find.text('No events coming up'), findsOneWidget);
    });

    testWidgets('without their options the list still works', (tester) async {
      final app = _App();
      app.api.failures['options'] = _down;
      app.rows([_swap]);
      await _pump(tester, app);
      expect(find.text('Cutting swap'), findsOneWidget);
      expect(_pill('Attending'), findsOneWidget);
      expect(_pill('Farmers market'), findsNothing);

      // The city sheet says so, and asks again.
      await _tap(tester, _pill('All cities'));
      expect(find.text('Cities didn’t load'), findsOneWidget);
      app.api.failures.clear();
      await _tap(tester, find.text('Try again'));
      expect(find.text('Calgary, AB'), findsOneWidget);
      expect(_pill('Farmers market'), findsOneWidget);
    });
  });

  group('pages', () {
    List<DateCard> page(int first) => [
      for (var i = first; i < first + 20; i++)
        _river(
          DateTime.utc(2026, 12, 26 + i).toIso8601String().substring(0, 10),
        ),
    ];

    testWidgets('the next one loads near the end', (tester) async {
      final app = _App();
      app.rows(page(0), next: 'p2');
      app.api.pages['p2'] = CursorPage(items: page(20));
      await _pump(tester, app);
      expect(app.api.callsTo('nextPage'), isEmpty);

      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, -9000),
        12000,
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(app.api.callsTo('nextPage'), hasLength(1));
      await tester.scrollUntilVisible(
        find.text('Feb 3, 2027  Wednesday', findRichText: true),
        600,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a short first page brings the next by itself', (tester) async {
      final app = _App();
      app.rows([_swap], next: 'p2');
      app.api.pages['p2'] = CursorPage(items: [_aroid]);
      await _pump(tester, app);
      expect(find.text('Rare aroid market'), findsOneWidget);
      expect(app.api.callsTo('nextPage'), hasLength(1));
    });

    testWidgets('a failure is said once and can be tried again', (
      tester,
    ) async {
      final app = _App();
      app.rows(page(0), next: 'p2');
      app.api.pages['p2'] = CursorPage(items: [_aroid]);
      app.api.failures['nextPage'] = _down;
      await _pump(tester, app);
      for (var i = 0; i < 12; i++) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(app.api.callsTo('nextPage'), hasLength(1));
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.byType(EventCard), findsWidgets);

      app.api.failures.clear();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(_settle);
      await tester.ensureVisible(find.text('Try again'));
      await tester.pump();
      await _tap(tester, find.text('Try again'));
      expect(app.api.callsTo('nextPage'), hasLength(2));
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('one viewer’s failure is not the next one’s', (tester) async {
      final app = _App();
      app.rows([_swap], next: 'p2');
      app.api.failures['nextPage'] = _down;
      await _pump(tester, app);
      expect(find.text('Try again'), findsOneWidget);

      app.api.failures.clear();
      app.api.pages['p2'] = CursorPage(items: [_aroid]);
      app.signIn('bob');
      await tester.pump();
      await tester.pump(_settle);
      await tester.pump();
      expect(find.text('Rare aroid market'), findsOneWidget);
    });
  });

  group('refreshing', () {
    Future<void> pull(WidgetTester tester) async {
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 400),
        1000,
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('a pull reads the list and the filters again', (tester) async {
      final app = _App();
      app.rows([_swap]);
      await _pump(tester, app);
      app.rows([_aroid]);
      await pull(tester);
      expect(find.text('Rare aroid market'), findsOneWidget);
      expect(app.api.callsTo('options'), hasLength(2));
    });

    testWidgets('a failed pull keeps the rows and says so', (tester) async {
      final app = _App();
      app.rows([_swap]);
      await _pump(tester, app);
      app.api.failures['list'] = _down;
      await pull(tester);
      expect(find.text('Cutting swap'), findsOneWidget);
      expect(
        find.widgetWithText(SnackBar, 'Check your connection and try again.'),
        findsOneWidget,
      );
      expect(find.text('Events didn’t load'), findsNothing);
    });

    testWidgets('its message leaves the plant check alone', (tester) async {
      final app = _App(inShell: true);
      app.rows([_swap]);
      await _pump(tester, app, bottomInset: 34);
      app.api.failures['list'] = _down;
      await pull(tester);
      await tester.pump(_settle);
      final bar = tester.getRect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.byType(Material),
        ),
      );
      final button = tester.getRect(find.byType(IdentifyFab));
      expect(bar.bottom, lessThan(button.top));
    });
  });

  group('coming back', () {
    testWidgets('to a list first built under an event', (tester) async {
      final app = _App(at: '/events/riverside');
      app.rows([_sale, _aroid]);
      await _pump(tester, app);
      expect(find.text('Page: /events/riverside'), findsOneWidget);
      app.now = DateTime.utc(2027, 1, 5);
      app.rows([_aroid]);
      app.router.pop();
      await tester.pump();
      await tester.pump(_settle);
      expect(_days(tester), ['Jan 9 Saturday']);
      expect(app.api.callsTo('list'), hasLength(2));
    });

    testWidgets('and rereading lets the next page load again', (tester) async {
      final app = _App();
      app.rows([_sale, _swap], next: 'p2');
      app.api.failures['nextPage'] = _down;
      await _pump(tester, app);
      expect(find.text('Try again'), findsOneWidget);

      app.router.go('/other');
      await tester.pump();
      await tester.pump(_settle);
      app.api.failures.clear();
      app.now = DateTime.utc(2026, 12, 27);
      app.rows([_sale, _river('2027-01-02')], next: 'p2');
      app.api.pages['p2'] = CursorPage(items: [_aroid]);
      app.router.go('/events');
      await tester.pump();
      await tester.pump(_settle);
      await tester.pump();
      expect(find.text('Try again'), findsNothing);
      expect(find.text('Rare aroid market'), findsOneWidget);
    });

    testWidgets('returning_after_a_reply_shows_it', (tester) async {
      final app = _App();
      app.rows([_river('2026-12-26')]);
      await _pump(tester, app);
      await _tap(tester, find.text('Riverside Farmers Market'));
      expect(
        find.text('Page: /events/riverside?date=river-2026-12-26'),
        findsOneWidget,
      );

      app.api.replyResult = (attendingCount: 19, myReply: Reply.attending);
      final replies = eventRepliesProvider('riverside', 'amy');
      app.container.listen(replies, (_, _) {});
      await app.container
          .read(replies.notifier)
          .send(_river('2026-12-26'), Reply.attending);
      app.router.pop();
      await tester.pump();
      await tester.pump(_settle);

      expect(find.text('19 attending'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(EventCard),
          matching: find.text('Attending'),
        ),
        findsOneWidget,
      );
      expect(app.api.callsTo('list'), hasLength(1));
    });

    testWidgets('a reply Attending to another date is under Attending', (
      tester,
    ) async {
      final app = _App();
      app.rows([_river('2026-12-26', myReply: Reply.attending)]);
      await _pump(tester, app);
      await _tapPill(tester, 'Attending');
      await _tap(tester, find.text('Riverside Farmers Market'));

      app.api.replyResult = (attendingCount: 12, myReply: Reply.attending);
      app.rows([
        _river('2026-12-26', myReply: Reply.attending),
        _river('2027-01-09', myReply: Reply.attending, attending: 12),
      ]);
      final replies = eventRepliesProvider('riverside', 'amy');
      app.container.listen(replies, (_, _) {});
      await app.container
          .read(replies.notifier)
          .send(_river('2027-01-09'), Reply.attending);
      app.router.pop();
      await tester.pump();
      await tester.pump(_settle);
      expect(_days(tester), ['Dec 26 Saturday', 'Jan 9, 2027 Saturday']);
    });

    /// Leaves the list by [away] and comes back.
    Future<void> leaveAndReturn(
      WidgetTester tester,
      _App app, {
      required bool byTab,
      required FutureOr<void> Function() meanwhile,
    }) async {
      byTab
          ? app.router.go('/other')
          : unawaited(app.router.push('/events/riverside'));
      await tester.pump();
      await tester.pump(_settle);
      await meanwhile();
      byTab ? app.router.go('/events') : app.router.pop();
      await tester.pump();
      await tester.pump(_settle);
    }

    for (final byTab in [true, false]) {
      final from = byTab ? 'another tab' : 'an event';
      testWidgets('from $from has no events of a host blocked there', (
        tester,
      ) async {
        final app = _App();
        app.rows([_swap, _aroid]);
        await _pump(tester, app);
        void emit({required bool blocked}) => app.container
            .read(authorBlockChangesProvider.notifier)
            .emit(username: 'pothos_pete', blocked: blocked);
        await leaveAndReturn(
          tester,
          app,
          byTab: byTab,
          meanwhile: () {
            app.rows([_aroid]);
            emit(blocked: true);
          },
        );
        expect(find.text('Cutting swap'), findsNothing);
        expect(find.text('Rare aroid market'), findsOneWidget);

        await leaveAndReturn(
          tester,
          app,
          byTab: byTab,
          meanwhile: () {
            app.rows([_swap, _aroid]);
            emit(blocked: false);
          },
        );
        expect(find.text('Cutting swap'), findsOneWidget);

        await leaveAndReturn(
          tester,
          app,
          byTab: byTab,
          meanwhile: () => app.container
              .read(authorMuteChangesProvider.notifier)
              .emit(username: 'pothos_pete', muted: true),
        );
        expect(app.api.callsTo('list'), hasLength(3));
      });

      testWidgets('from $from catches up after a failed reread', (
        tester,
      ) async {
        final app = _App();
        app.rows([_swap]);
        await _pump(tester, app);
        await leaveAndReturn(
          tester,
          app,
          byTab: byTab,
          meanwhile: () async {
            app.api.failures['list'] = _down;
            final list = app.container.read(
              eventsListProvider(const EventFilters(), 'amy').notifier,
            );
            await expectLater(list.refresh(), throwsA(_down));
          },
        );
        // Failed again, without a word.
        expect(app.api.callsTo('list'), hasLength(3));
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('Cutting swap'), findsOneWidget);

        app.api.failures.clear();
        app.rows([_aroid]);
        await leaveAndReturn(tester, app, byTab: byTab, meanwhile: () {});
        expect(find.text('Rare aroid market'), findsOneWidget);
      });

      testWidgets('from $from sees what has started since', (tester) async {
        final app = _App()..now = DateTime.utc(2026, 12, 20, 5);
        app.rows([_sale, _river('2027-01-02')]);
        await _pump(tester, app);
        expect(_days(tester), ['Dec 20 Sunday', 'Jan 2, 2027 Saturday']);
        await leaveAndReturn(
          tester,
          app,
          byTab: byTab,
          meanwhile: () => app.now = DateTime.utc(2027, 1, 1, 18),
        );
        expect(_days(tester), ['Happening now', 'Jan 2 Saturday']);
        // Nothing has ended, so there is nothing to ask the server.
        expect(app.api.callsTo('list'), hasLength(1));
      });
    }

    final create = find.text('Create event');

    for (final byTab in [true, false]) {
      testWidgets(
        'asks once who may host, from ${byTab ? 'a tab' : 'a page'}',
        (tester) async {
          final app = _App(options: _optionsFor(canCreate: true));
          app.rows([_swap]);
          await _pump(tester, app);
          expect(create, findsOneWidget);

          // Premium is gone, and there is an event in a new city.
          final asked = app.api.hold('options');
          app.api.optionsResult = const EventOptions(
            cities: [EventCity(key: 'banff', label: 'Banff, AB')],
          );
          await leaveAndReturn(tester, app, byTab: byTab, meanwhile: () {});
          // As it was, until the answer is here.
          expect(create, findsOneWidget);
          expect(app.api.callsTo('options'), hasLength(2));
          asked.complete();
          await tester.pump();
          await tester.pump(_settle);
          expect(create, findsNothing);
          expect(find.textContaining('with a premium account'), findsOneWidget);
          expect(app.api.callsTo('options'), hasLength(2));
          await _tap(tester, _pill('All cities'));
          expect(find.text('Banff, AB'), findsOneWidget);
        },
      );
    }

    testWidgets('keeps the last answer when asking who may host fails', (
      tester,
    ) async {
      final app = _App(options: _optionsFor(canCreate: true));
      app.rows([_swap]);
      await _pump(tester, app);
      app.api.failures['options'] = _down;
      await leaveAndReturn(tester, app, byTab: true, meanwhile: () {});
      expect(app.api.callsTo('options').length, greaterThan(1));
      expect(create, findsOneWidget);
      expect(_pill('Farmers market'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('to the app asks once who may host', (tester) async {
      final app = _App();
      app.rows([_swap]);
      await _pump(tester, app);
      app.api.optionsResult = _optionsFor(canCreate: true);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      await tester.pump(_settle);
      expect(create, findsOneWidget);
      expect(app.api.callsTo('options'), hasLength(2));
    });

    testWidgets('to the app sees what has started since', (tester) async {
      final app = _App()..now = DateTime.utc(2026, 12, 20, 5);
      app.rows([_sale]);
      await _pump(tester, app);
      expect(_days(tester), ['Dec 20 Sunday']);
      app.now = DateTime.utc(2026, 12, 25);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      await tester.pump();
      expect(_days(tester), ['Happening now']);
    });

    testWidgets('drops an event that has ended since', (tester) async {
      final app = _App();
      app.rows([_sale, _aroid]);
      await _pump(tester, app);
      await leaveAndReturn(
        tester,
        app,
        byTab: true,
        meanwhile: () {
          app.now = DateTime.utc(2027, 1, 5);
          app.rows([_aroid]);
        },
      );
      expect(_days(tester), ['Jan 9 Saturday']);
    });
  });

  group('fits', () {
    for (final phone in testPhones) {
      testWidgets(phoneName(phone), (tester) async {
        final app = _App(options: _optionsFor(canCreate: true));
        app.rows(_mockRows(river: Reply.attending));
        await _pump(tester, app, phone: phone);
        await expectAccessible(tester);
        for (var i = 0; i < 12; i++) {
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -500),
          );
          await tester.pump(const Duration(milliseconds: 200));
          expect(tester.takeException(), isNull);
        }
        await expectAccessible(tester);
      });

      testWidgets('with nothing to show, ${phoneName(phone)}', (tester) async {
        final app = _App();
        await _pump(tester, app, phone: phone);
        await expectAccessible(tester);
        await _tapPill(tester, 'Market');
        await expectAccessible(tester);
        app.api.failures['list'] = _down;
        await _tapPill(tester, 'Other');
        await expectAccessible(tester);
        app.api
          ..failures.clear()
          ..hold('list');
        await _tapPill(tester, 'Store promo');
        expect(tester.takeException(), isNull);
      });
    }

    for (final (phone, inShell) in [
      (usualPhone, false),
      (smallLargeText, false),
      (usualPhone, true),
    ]) {
      final where = '${phoneName(phone)}${inShell ? ' in the shell' : ''}';
      testWidgets('the_last_card_clears_the_button $where', (tester) async {
        final app = _App(inShell: inShell);
        app.rows(_mockRows());
        await _pump(tester, app, phone: phone, bottomInset: inShell ? 34 : 0);
        for (var i = 0; i < 20; i++) {
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -500),
          );
          await tester.pump(const Duration(milliseconds: 200));
        }
        final last = tester.getRect(find.byType(EventCard).last);
        final button = tester.getRect(find.byType(IdentifyFab));
        expect(last.bottom, lessThanOrEqualTo(button.top));
      });
    }

    testWidgets('card_fits_at_320_and_200_percent', (tester) async {
      final now = DateTime.utc(2026, 12, 25, 18);
      Future<void> show(TestPhone phone) => pumpOnPhone(
        tester,
        phone,
        EventCard(
          card: _river(
            '2026-12-26',
            note: 'Indoors today',
            myReply: Reply.attending,
          ),
          now: now,
          viewerZone: 'America/Edmonton',
          onTap: () {},
          hosting: true,
        ),
      );
      Rect photo() => tester.getRect(find.byType(EventCover));
      Rect title() => tester.getRect(find.text('Riverside Farmers Market'));

      await show(smallLargeText);
      expect(tester.takeException(), isNull);
      expect(photo().bottom, lessThan(title().top));

      await show((width: 320, scale: 1.4, brightness: Brightness.dark));
      expect(tester.takeException(), isNull);
      expect(photo().left, greaterThan(title().right));
    });
  });

  testWidgets('a card is one button, read in order', (tester) async {
    Future<SemanticsNode> node(DateCard card, {bool hosting = false}) async {
      await pumpOnPhone(
        tester,
        usualPhone,
        EventCard(
          card: card,
          now: DateTime.utc(2026, 12, 25, 18),
          viewerZone: 'America/Edmonton',
          onTap: () {},
          hosting: hosting,
        ),
      );
      final found = tester.getSemantics(find.byType(EventCard));
      expect(found, isSemantics(isButton: true, hasTapAction: true));
      expect(found.childrenCount, 0);
      return found;
    }

    final handle = tester.ensureSemantics();
    expect(
      (await node(
        _river(
          '2026-12-26',
          note: 'Indoors today',
          myReply: Reply.attending,
          attending: 19,
        ),
      )).label,
      'Riverside Farmers Market, 9:00 AM, Indoors today, '
      'Calgary, AB, Riverside Community Hall, hosted by riverside_market, '
      'you’re attending, 19 attending',
    );
    expect(
      (await node(
        _river('2027-01-02', cancelled: true, note: 'Hall closed'),
      )).label,
      'Cancelled: Riverside Farmers Market, 9:00 AM, Hall closed, '
      'Calgary, AB, Riverside Community Hall, hosted by riverside_market',
    );
    expect(
      (await node(_aroid, hosting: true)).label,
      endsWith('hosted by you, 23 attending'),
    );
    handle.dispose();
  });

  testWidgets('the plant check has the shell’s icon', (tester) async {
    await _pump(tester, _App());
    expect(
      find.descendant(
        of: find.byType(IdentifyFab),
        matching: find.byIcon(LucideIcons.stethoscope),
      ),
      findsOneWidget,
    );
  });
}
