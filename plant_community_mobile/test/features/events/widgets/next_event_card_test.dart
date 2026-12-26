// The soonest event, at the top of the forum.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/widgets/event_cover.dart';
import 'package:plant_community_mobile/features/events/widgets/next_event_card.dart';
import 'package:plant_community_mobile/features/forum/forum_screen.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/forum/widgets/home/forum_season_card.dart';

import '../../forum/support/forum_test_support.dart';
import '../support/event_builders.dart';
import '../support/form_app.dart';
import '../support/phone_matrix.dart';
import '../support/thread_app.dart' show testThread, threadPath;

const _refused = EventFailure(FailureKind.refused, 'No.', status: 403);
const _market = 'Riverside Farmers Market';
const _swap = 'Winter cutting swap';

DateCard _row({
  String title = _market,
  String start = '2026-12-26T09:00',
  String end = '2026-12-26T15:00',
  bool allDay = false,
  bool online = false,
  String venue = 'Riverside Community Hall',
  String city = 'Calgary',
}) => aMockCard(
  title == _market ? 'd1' : 'd2',
  slug: title == _market ? 'market' : 'swap',
  title: title,
  category: 'farmers-market',
  start: start,
  end: end,
  allDay: allDay,
  online: online,
  venue: venue,
  city: city,
  attending: 18,
);

/// Friday, December 25, noon in Alberta, with [rows] coming up.
FormApp _app({
  String? viewer = 'amy',
  List<DateCard>? rows,
  String zone = 'America/Edmonton',
  DateTime Function()? clock,
}) {
  final app = FormApp(
    viewer: viewer,
    zone: zone,
    now: DateTime.utc(2026, 12, 25, 18),
    clock: clock,
  );
  app.api
    ..listResult = CursorPage(items: rows ?? [_row()])
    ..detailResult = aMockEvent(
      slug: 'market',
      upcoming: [
        aMockDate('d1', start: '2026-12-26T09:00', end: '2026-12-26T15:00'),
      ],
    );
  app.forum.categories = [
    for (var i = 0; i < 4; i++)
      aForumCategory('Shelf $i', [
        for (var j = 0; j < 4; j++) ('f$i$j', 'Forum $i$j'),
      ]),
  ];
  return app;
}

/// Opens the app on the forum.
Future<void> _open(
  WidgetTester tester,
  FormApp app, {
  TestPhone phone = usualPhone,
}) => pumpTab(tester, app, AppRoutes.forum, phone: phone);

/// Goes there as a press on its tab does.
Future<void> _goTo(WidgetTester tester, FormApp app, String path) async {
  app.router.go(path);
  await settle(tester);
}

/// Opens a page over the one in view.
Future<void> _push(WidgetTester tester, FormApp app, String path) async {
  unawaited(app.router.push(path));
  await settle(tester);
}

Future<void> _back(WidgetTester tester, FormApp app) async {
  app.router.pop();
  await settle(tester);
}

void _change(FormApp app, EventChange change) =>
    app.container.read(eventChangesProvider.notifier).add(change);

const _cancelled = DateChanged(slug: 'market', date: 'd1', cancelled: true);

Future<void> _resume(WidgetTester tester) async {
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
  await settle(tester);
}

final _title = find.text('Next event');

/// Off-screen counts: it is there, above what is in view.
String? _shown(WidgetTester tester) => tester
    .widgetList<NextEventCard>(find.byType(NextEventCard, skipOffstage: false))
    .singleOrNull
    ?.card
    .event
    .title;

ScrollPosition _scroll(WidgetTester tester) => tester
    .stateList<ScrollableState>(
      find.descendant(
        of: find.byType(ForumScreen),
        matching: find.byType(Scrollable),
      ),
    )
    .firstWhere((s) => s.position.axis == Axis.vertical)
    .position;

Future<void> _scrollTo(WidgetTester tester, double offset) async {
  _scroll(tester).jumpTo(offset);
  await tester.pump();
}

Future<void> _pullToRefresh(WidgetTester tester) async {
  await tester.fling(find.byType(ForumScreen), const Offset(0, 400), 1000);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await settle(tester);
}

/// Drags as a finger does.
Future<void> _dragDown(WidgetTester tester, double by) async {
  await tester.drag(find.byType(ForumScreen), Offset(0, -by));
  await tester.pump();
}

/// What of [wanted] a screen reader comes to, in its order.
List<String> _readOut(WidgetTester tester, List<String> wanted) => [
  for (final node in tester.semantics.simulatedAccessibilityTraversal())
    for (final one in wanted)
      if (node.label.toLowerCase().contains(one.toLowerCase())) one,
];

double _topOf(WidgetTester tester, Finder finder) =>
    tester.getTopLeft(finder).dy;

void main() {
  setUpAll(loadAppFonts);

  for (final viewer in ['amy', null]) {
    testWidgets('shows_the_soonest_event ${viewer ?? 'signed out'}', (
      tester,
    ) async {
      final app = _app(
        viewer: viewer,
        rows: [
          _row(),
          _row(title: _swap),
        ],
      );
      await _open(tester, app);
      expect(_title, findsOneWidget);
      expect(find.text('Sat, Dec 26, 9:00 AM'), findsOneWidget);
      expect(find.text(_market), findsOneWidget);
      expect(
        find.text('Riverside Community Hall, Calgary, AB'),
        findsOneWidget,
      );
      expect(find.text('18 attending'), findsOneWidget);
      expect(find.text(_swap), findsNothing);
      if (viewer != null) {
        expect(
          _topOf(tester, find.byType(ForumSeasonCard)) -
              tester.getBottomLeft(find.byType(NextEventCard)).dy,
          20,
        );
      }

      await press(tester, find.text(_market));
      expect(app.at, '/events/market?date=d1');
    });
  }

  testWidgets('no_event_leaves_no_gap', (tester) async {
    await _open(tester, _app(rows: const []));
    expect(_title, findsNothing);
    expect(tester.getSize(find.byType(NextEventSection)).height, 0);
  });

  testWidgets('a_failure_is_silent', (tester) async {
    final app = _app()..api.failures['list'] = _refused;
    await _open(tester, app);
    expect(tester.getSize(find.byType(NextEventSection)).height, 0);
    expect(find.text('No.'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Forum 00'), findsOneWidget);
  });

  testWidgets('the_forum_does_not_wait_for_it', (tester) async {
    final app = _app();
    final hold = app.api.hold('list');
    await _open(tester, app);
    expect(find.byType(ForumSeasonCard), findsOneWidget);
    expect(find.text('Forum 00'), findsOneWidget);
    expect(tester.getSize(find.byType(NextEventSection)).height, 0);

    hold.complete();
    await settle(tester);
    expect(_shown(tester), _market);
  });

  group('a_late_answer_does_not_move_a_scrolled_page', () {
    /// The forum, scrolled before the event is known.
    Future<FormApp> openLate(WidgetTester tester) async {
      final app = _app();
      final hold = app.api.hold('list');
      await _open(tester, app);
      await _scrollTo(tester, 300);
      final before = _topOf(tester, find.text('Forum 10'));
      hold.complete();
      await settle(tester);
      expect(_shown(tester), isNull);
      expect(_topOf(tester, find.text('Forum 10')), before);
      return app;
    }

    testWidgets('and shows after a refresh, even one that fails', (
      tester,
    ) async {
      final app = await openLate(tester);
      app.api.failures['list'] = _refused;
      await _scrollTo(tester, 0);
      await _pullToRefresh(tester);
      expect(_shown(tester), _market);
    });

    testWidgets('and shows on the next visit', (tester) async {
      final app = await openLate(tester);
      await _goTo(tester, app, AppRoutes.profile);
      await _goTo(tester, app, AppRoutes.forum);
      expect(_shown(tester), _market);
    });

    testWidgets('and shows once the page is at its top', (tester) async {
      await openLate(tester);
      await _scrollTo(tester, 100);
      expect(_shown(tester), isNull);
      await _scrollTo(tester, 0);
      expect(_shown(tester), _market);
    });

    testWidgets('nor on coming back from a page of the forum', (tester) async {
      final app = await openLate(tester);
      final before = _topOf(tester, find.text('Forum 10'));
      unawaited(app.router.push('/forum/boards/f10'));
      await settle(tester);
      app.router.pop();
      await settle(tester);
      expect(app.at, AppRoutes.forum);
      expect(_shown(tester), isNull);
      expect(_topOf(tester, find.text('Forum 10')), before);
    });
  });

  testWidgets('one that goes does not move a scrolled page either', (
    tester,
  ) async {
    final app = _app();
    await _open(tester, app);
    await _scrollTo(tester, 400);
    final before = _topOf(tester, find.text('Forum 10'));
    app.api.listResult = const CursorPage(items: []);
    app.container
        .read(eventChangesProvider.notifier)
        .add(const EventRemoved('market'));
    await settle(tester);
    expect(_topOf(tester, find.text('Forum 10')), before);

    await _scrollTo(tester, 0);
    expect(_shown(tester), isNull);
  });

  group('with the forum scrolled', () {
    testThread('a reply made in a topic shows its count on return', (
      tester,
    ) async {
      const slug = 'swap-ab12cd';
      const date = '2026-12-26';
      final app = _app(
        rows: [
          aMockCard(
            date,
            slug: slug,
            title: _market,
            start: '${date}T09:00',
            end: '${date}T15:00',
            attending: 18,
          ),
        ],
      );
      app.api.replyResult = (attendingCount: 19, myReply: Reply.attending);
      app.forum
        ..topicDetail = topicDetail(
          title: _market,
          event: aThreadEvent(next: aMarketDay(date, attending: 18)),
        )
        ..posts = CursorPage(items: [post(id: 1)]);
      await _open(tester, app);
      await _scrollTo(tester, 300);
      // The server's own answer is not in yet.
      app.api.hold('list');
      await _push(tester, app, threadPath);
      await press(tester, find.text('Attending'));
      await _back(tester, app);
      expect(_scroll(tester).pixels, 300);
      expect(find.text('19 attending', skipOffstage: false), findsOneWidget);
    });

    testThread('one cancelled by way of a topic is gone at the top', (
      tester,
    ) async {
      final app = _app();
      await _open(tester, app);
      await _scrollTo(tester, 400);
      final before = _topOf(tester, find.text('Forum 10'));
      await _push(tester, app, threadPath);
      await _push(tester, app, '/events/market?date=d1');
      app.api.listResult = CursorPage(items: [_row(title: _swap)]);
      _change(app, _cancelled);
      await _back(tester, app);
      await _back(tester, app);
      expect(app.at, AppRoutes.forum);
      expect(_topOf(tester, find.text('Forum 10')), before);
      await _scrollTo(tester, 0);
      expect(_shown(tester), _swap);
    });

    testWidgets('one of a member blocked by way of a page is gone at the top', (
      tester,
    ) async {
      final app = _app();
      await _open(tester, app);
      await _scrollTo(tester, 400);
      final before = _topOf(tester, find.text('Forum 10'));
      await _push(tester, app, '/forum/boards/f10');
      app.api.listResult = const CursorPage(items: []);
      app.container
          .read(authorBlockChangesProvider.notifier)
          .emit(username: 'riverside_market', blocked: true);
      await _back(tester, app);
      expect(_shown(tester), _market);
      expect(_topOf(tester, find.text('Forum 10')), before);
      await _scrollTo(tester, 0);
      expect(_shown(tester), isNull);
    });

    testWidgets('one cancelled on its own page is gone on the way back', (
      tester,
    ) async {
      final app = _app();
      await _open(tester, app);
      await _scrollTo(tester, 60);
      await tester.tap(find.text(_market));
      await settle(tester);
      app.api.listResult = CursorPage(items: [_row(title: _swap)]);
      final hold = app.api.hold('list');
      _change(app, _cancelled);
      await _back(tester, app);
      expect(_scroll(tester).pixels, 60);
      expect(_shown(tester), isNull);
      hold.complete();
      await settle(tester);
      expect(_shown(tester), _swap);
    });

    testWidgets('a visit takes its own answer, however late', (tester) async {
      final app = _app();
      await _open(tester, app);
      await _scrollTo(tester, 300);
      await _goTo(tester, app, AppRoutes.profile);
      app.api.listResult = CursorPage(items: [_row(title: _swap)]);
      final hold = app.api.hold('list');
      _change(app, _cancelled);
      await _goTo(tester, app, AppRoutes.forum);
      expect(_scroll(tester).pixels, 300);
      expect(_shown(tester), isNull);
      hold.complete();
      await settle(tester);
      expect(_shown(tester), _swap);

      // That was the visit: what comes now waits again.
      app.api.listResult = CursorPage(items: [_row()]);
      _change(app, EventReplaced(anEvent(slug: 'market')));
      await settle(tester);
      expect(_shown(tester), _swap);
    });

    testWidgets('a visit whose reader scrolls on is over', (tester) async {
      final app = _app();
      await _open(tester, app);
      await _scrollTo(tester, 200);
      await _goTo(tester, app, AppRoutes.profile);
      app.api.listResult = CursorPage(items: [_row(title: _swap)]);
      final hold = app.api.hold('list');
      await _goTo(tester, app, AppRoutes.forum);
      await _dragDown(tester, 100);
      final before = _topOf(tester, find.text('Forum 10'));
      hold.complete();
      await settle(tester);
      expect(_shown(tester), _market);
      expect(_topOf(tester, find.text('Forum 10')), before);
    });

    testWidgets('a visit counts when the forum was left on its own page', (
      tester,
    ) async {
      final app = _app();
      await _open(tester, app);
      await _scrollTo(tester, 300);
      await _push(tester, app, '/forum/boards/f10');
      final shell = StatefulNavigationShell.of(
        tester.element(find.byType(ForumScreen, skipOffstage: false)),
      );
      shell.goBranch(4);
      await settle(tester);
      expect(app.at, AppRoutes.profile);
      app.api.listResult = CursorPage(items: [_row(title: _swap)]);
      shell.goBranch(3);
      await settle(tester);
      expect(app.at, '/forum/boards/f10');
      await _back(tester, app);
      expect(app.at, AppRoutes.forum);
      expect(_scroll(tester).pixels, 300);
      expect(_shown(tester), _swap);
    });
  });

  testWidgets('a screen reader comes to it before the season', (tester) async {
    final handle = tester.ensureSemantics();
    await _open(tester, _app());
    const inOrder = ['Next event', _market, 'Your season', 'Shelf 0'];
    expect(_readOut(tester, inOrder), inOrder);
    handle.dispose();
  });

  testWidgets('refresh_asks_again', (tester) async {
    final app = _app();
    await _open(tester, app);
    app.api.listResult = CursorPage(items: [_row(title: _swap)]);
    final hold = app.api.hold('list');
    await _pullToRefresh(tester);
    expect(_shown(tester), _market, reason: 'it stays meanwhile');
    hold.complete();
    await settle(tester);
    expect(_shown(tester), _swap);
  });

  testWidgets('one cancelled on its page is gone on the way back', (
    tester,
  ) async {
    final app = _app();
    await _open(tester, app);
    await press(tester, find.text(_market));
    app.api.listResult = CursorPage(items: [_row(title: _swap)]);
    app.container
        .read(eventChangesProvider.notifier)
        .add(const DateChanged(slug: 'market', date: 'd1', cancelled: true));
    app.router.pop();
    await settle(tester);
    expect(app.at, AppRoutes.forum);
    expect(_shown(tester), _swap);
  });

  group('one that has ended', () {
    testWidgets('gives way on the next visit', (tester) async {
      var now = DateTime.utc(2026, 12, 25, 18);
      final app = _app(clock: () => now);
      await _open(tester, app);
      expect(_shown(tester), _market);
      now = DateTime.utc(2026, 12, 27);
      app.api.listResult = CursorPage(
        items: [
          _row(
            title: _swap,
            start: '2027-01-02T09:00',
            end: '2027-01-02T15:00',
          ),
        ],
      );
      await _goTo(tester, app, AppRoutes.profile);
      await _goTo(tester, app, AppRoutes.forum);
      expect(_shown(tester), _swap);
    });

    testWidgets('goes even when nothing says what is next', (tester) async {
      var now = DateTime.utc(2026, 12, 25, 18);
      final app = _app(clock: () => now);
      await _open(tester, app);
      now = DateTime.utc(2026, 12, 27);
      app.api.failures['list'] = _refused;
      await _resume(tester);
      expect(_shown(tester), isNull);
    });

    testWidgets('gives way when the app is opened again', (tester) async {
      var now = DateTime.utc(2026, 12, 25, 18);
      final app = _app(clock: () => now);
      await _open(tester, app);
      now = DateTime.utc(2026, 12, 27);
      app.api.listResult = const CursorPage(items: []);
      await _resume(tester);
      expect(_shown(tester), isNull);
    });
  });

  testWidgets('one that failed is asked for again on the next visit', (
    tester,
  ) async {
    final app = _app()..api.failures['list'] = _refused;
    await _open(tester, app);
    app.api.failures.clear();
    await _goTo(tester, app, AppRoutes.profile);
    await _goTo(tester, app, AppRoutes.forum);
    expect(_shown(tester), _market);
  });

  for (final (name, again) in [
    (
      'visit',
      (WidgetTester tester, FormApp app) async {
        await _goTo(tester, app, AppRoutes.profile);
        await _goTo(tester, app, AppRoutes.forum);
      },
    ),
    ('app resume', (WidgetTester tester, FormApp app) => _resume(tester)),
  ]) {
    testWidgets('a $name asks again quietly', (tester) async {
      final app = _app();
      await _open(tester, app);
      app.api.listResult = CursorPage(items: [_row(title: _swap)]);
      final hold = app.api.hold('list');
      await again(tester, app);
      expect(app.api.callsTo('list'), hasLength(2));
      expect(_shown(tester), _market, reason: 'it stays meanwhile');
      hold.complete();
      await settle(tester);
      expect(_shown(tester), _swap);
    });

    testWidgets('a $name that fails keeps the card, which still changes', (
      tester,
    ) async {
      final app = _app();
      await _open(tester, app);
      app.api.failures['list'] = _refused;
      await again(tester, app);
      expect(app.api.callsTo('list'), hasLength(2));
      expect(_shown(tester), _market);
      _change(
        app,
        const DateChanged(slug: 'market', date: 'd1', attendingCount: 19),
      );
      await settle(tester);
      expect(find.text('19 attending'), findsOneWidget);
    });
  }

  testWidgets('an app opened again on a page of the forum asks on the way '
      'back', (tester) async {
    final app = _app();
    await _open(tester, app);
    await _scrollTo(tester, 300);
    await _push(tester, app, '/forum/boards/f10');
    app.api.listResult = CursorPage(items: [_row(title: _swap)]);
    await _resume(tester);
    expect(app.api.callsTo('list'), hasLength(1));

    await _back(tester, app);
    expect(app.api.callsTo('list'), hasLength(2));
    expect(_shown(tester), _market, reason: 'the page is not moved');
    await _scrollTo(tester, 0);
    expect(_shown(tester), _swap);

    // Once is enough.
    await _push(tester, app, '/forum/boards/f10');
    await _back(tester, app);
    expect(app.api.callsTo('list'), hasLength(2));
  });

  testWidgets('a_new_viewer_starts_fresh', (tester) async {
    final app = _app();
    await _open(tester, app);
    // Else it would be kept, as a scrolled page is not moved.
    await _scrollTo(tester, 300);
    app.api.failures['list'] = _refused;
    app.signIn('ben');
    await settle(tester);
    expect(_shown(tester), isNull);
  });

  group('the card', () {
    Future<void> pump(
      WidgetTester tester,
      DateCard card, {
      String zone = 'America/Edmonton',
      TestPhone phone = usualPhone,
    }) => pumpOnPhone(
      tester,
      phone,
      NextEventCard(
        card: card,
        now: DateTime.utc(2026, 12, 25, 18),
        viewerZone: zone,
        onTap: () {},
      ),
    );

    testWidgets('says when, in words that fit the event', (tester) async {
      for (final (row, zone, text) in [
        (_row(), 'America/Toronto', 'Sat, Dec 26, 9:00 AM Calgary time'),
        (
          _row(online: true),
          'America/Toronto',
          'Sat, Dec 26, 10:00 AM your time',
        ),
        (
          _row(
            start: '2026-12-26T00:00',
            end: '2026-12-28T00:00',
            allDay: true,
          ),
          'America/Edmonton',
          'Sat, Dec 26 to Sun, Dec 27, All day',
        ),
        (
          _row(start: '2026-12-24T09:00', end: '2027-01-03T17:00'),
          'America/Edmonton',
          'Until Jan 3',
        ),
        (
          _row(start: '2027-01-02T09:00', end: '2027-01-02T15:00'),
          'America/Edmonton',
          'Sat, Jan 2, 2027, 9:00 AM',
        ),
      ]) {
        await pump(tester, row, zone: zone);
        expect(find.text(text), findsOneWidget, reason: text);
      }
    });

    testWidgets('says where, if that is known', (tester) async {
      await pump(tester, _row(online: true));
      expect(find.text('Online'), findsOneWidget);
      await pump(tester, _row(venue: ''));
      expect(find.text('Calgary, AB'), findsOneWidget);
    });

    testWidgets('is one button to a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      await pump(tester, _row());
      expect(
        tester.getSemantics(find.byType(NextEventCard)),
        isSemantics(
          isButton: true,
          hasTapAction: true,
          label:
              '$_market, Sat, Dec 26, 9:00 AM, '
              'Riverside Community Hall, Calgary, AB, 18 attending',
        ),
      );
      handle.dispose();
    });

    testWidgets('is laid out as in the mockup', (tester) async {
      await pump(tester, _row());
      final cover = tester.getRect(find.byType(EventCover));
      final card = tester.getRect(find.byType(NextEventCard));
      expect(cover.size, const Size(104, 104));
      expect(card.right - cover.right, 14);
      expect(cover.top - card.top, 14);
    });

    for (final phone in testPhones) {
      testWidgets('fits ${phoneName(phone)}', (tester) async {
        final app = _app(
          rows: [
            _row(
              title: _swap,
              venue: 'The Northside Curling Club and Community Greenhouse',
              city: 'Medicine Hat',
            ),
          ],
        );
        await _open(tester, app, phone: phone);
        expect(_shown(tester), _swap);
        expect(tester.takeException(), isNull);
        await pump(tester, _row(), phone: phone);
        expect(tester.takeException(), isNull);
        await expectAccessible(tester);
      });
    }
  });
}
