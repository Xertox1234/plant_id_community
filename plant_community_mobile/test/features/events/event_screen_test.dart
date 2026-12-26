import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plant_community_mobile/core/theme/app_theme.dart';
import 'package:plant_community_mobile/core/theme/green_thumb_extension.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/providers/shown_event.dart';
import 'package:plant_community_mobile/features/events/screens/event_screen.dart';
import 'package:plant_community_mobile/features/events/services/event_openers.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/events_clock.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/events/widgets/event_facts.dart';
import 'package:plant_community_mobile/features/events/widgets/event_parts.dart';
import 'package:plant_community_mobile/features/events/widgets/event_sheets.dart';
import 'package:plant_community_mobile/features/events/widgets/other_dates.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_buttons.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_card.dart';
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

const _slug = 'swap-ab12cd';

// Refusals: they are not retried, so no timer outlives the test.
const _down = EventFailure(
  FailureKind.refused,
  'Check your connection and try again.',
);

EventDateRow _saturday(
  String day, {
  String start = '09:00',
  String note = '',
  bool cancelled = false,
  Reply? myReply,
  int attending = 0,
}) => aMockDate(
  day,
  start: '${day}T$start',
  end: '${day}T15:00',
  note: note,
  cancelled: cancelled,
  myReply: myReply,
  attending: attending,
);

final _dec26 = _saturday('2026-12-26', note: 'Indoors today', attending: 18);
final _later = [
  _saturday('2027-01-02', cancelled: true, note: 'Hall closed for New Year'),
  _saturday('2027-01-09', attending: 11),
  _saturday('2027-01-16', start: '10:00', attending: 7),
  _saturday('2027-01-23', attending: 4),
];

/// The mockup's market: 18 Saturdays, five of them listed.
EventDetail _market({
  EventDateRow? first,
  EventStatus status = EventStatus.live,
  int count = 18,
  bool hasReported = false,
}) => aMockEvent(
  status: status,
  upcoming: [first ?? _dec26, ..._later],
  count: count,
  hasReported: hasReported,
);

final _names = [
  for (final name in [
    'leaf_ledger',
    'pothos_pete',
    'fern_and_fable',
    'north_sill',
    'kelp_and_kale',
    'tinycactus',
  ])
    MemberCard(username: name),
  for (var i = 1; i <= 13; i++) MemberCard(username: 'member_$i'),
];

/// Two tabs, with event pages above either and a sign-in page above both.
class _App {
  _App({
    EventDetail? event,
    String? viewer = 'amy',
    String username = 'mossy_window',
    this.at = '/events/$_slug',
  }) {
    api
      ..detailResult = event
      ..attendeesResult = CursorPage(items: _names);
    container = ProviderContainer(
      overrides: [
        eventsApiProvider.overrideWithValue(api),
        forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
        _viewer.overrideWith(() => _Viewer(viewer)),
        viewerZoneProvider.overrideWith((ref) async => zone),
        eventsClockProvider.overrideWithValue(() => now),
        userProfileServiceProvider.overrideWith(
          () => FakeUserProfileService(username: username),
        ),
        eventShareProvider.overrideWithValue((uri, origin) async {
          shared.add((uri: uri, origin: origin));
        }),
        eventCalendarProvider.overrideWithValue((entry) async {
          calendar.add(entry);
          return onCalendar();
        }),
        eventBrowserProvider.overrideWithValue((uri) async {
          opened.add(uri);
          return browserOpens;
        }),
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
  String? zone = 'America/Edmonton';

  final String at;
  final api = FakeEventsApi();
  final shared = <({Uri uri, Rect? origin})>[];
  final opened = <Uri>[];
  bool browserOpens = true;
  final calendar = <CalendarEntry>[];
  Future<bool> Function() onCalendar = () async => true;
  late final ProviderContainer container;

  static StatefulShellBranch _tab(String path, List<RouteBase> routes) =>
      StatefulShellBranch(
        routes: [
          GoRoute(
            path: path,
            builder: (_, _) => Text('Tab $path'),
            routes: routes,
          ),
        ],
      );

  late final router = GoRouter(
    initialLocation: at,
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => shell,
        branches: [
          _tab('/forum', []),
          _tab('/events', [
            GoRoute(
              path: ':slug',
              builder: (_, state) => EventScreen(
                slug: state.pathParameters['slug']!,
                date: state.uri.queryParameters['date'],
              ),
            ),
          ]),
        ],
      ),
      GoRoute(
        path: '/login',
        builder: (_, state) => Scaffold(
          appBar: AppBar(),
          body: Text('From: ${state.uri.queryParameters['from']}'),
        ),
      ),
    ],
  );

  void signIn(String? viewer) => container.read(_viewer.notifier).set(viewer);

  EventOnScreen? get shown => container.read(shownEventProvider);

  String get address => router.routerDelegate.state.uri.toString();

  List<Object?> get sent =>
      api.callsTo('reply').map((call) => call.args.last).toList();
}

const _settle = Duration(milliseconds: 400);

Future<void> _wait(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(_settle);
}

/// Tall enough to have the whole page in reach.
const _tall = 2600.0;

Future<void> _pump(
  WidgetTester tester,
  _App app, {
  TestPhone phone = usualPhone,
  double height = _tall,
}) async {
  tester.view.physicalSize = Size(phone.width, height);
  tester.view.devicePixelRatio = 1;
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
  await _wait(tester);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await _wait(tester);
}

Future<void> _press(WidgetTester tester, String reply) => _tap(
  tester,
  find.descendant(of: find.byType(ReplyButtons), matching: find.text(reply)),
);

Future<void> _openReport(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('More'));
  await _tap(tester, find.text('Report'));
}

/// Pulls the page down to refresh it.
Future<void> _pull(WidgetTester tester) async {
  await tester.fling(
    find.byType(SingleChildScrollView).first,
    const Offset(0, 400),
    1000,
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

EventDateFact _date(WidgetTester tester) =>
    tester.widget(find.byType(EventDateFact));

Reply? _chosen(WidgetTester tester) =>
    tester.widget<ReplyButtons>(find.byType(ReplyButtons)).reply;

Finder _inReplyCard(String text) =>
    find.descendant(of: find.byType(ReplyCard), matching: find.text(text));

Finder _inOtherDates(String text) =>
    find.descendant(of: find.byType(OtherDates), matching: find.text(text));

void main() {
  setUpAll(loadAppFonts);

  group('the mockups', () {
    testWidgets('event', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);

      expect(find.byTooltip('Add to calendar'), findsOneWidget);
      expect(find.byTooltip('Share'), findsOneWidget);
      expect(find.byTooltip('More'), findsOneWidget);
      expect(find.text('Riverside Farmers Market'), findsOneWidget);
      expect(find.text('Farmers market, hosted by'), findsOneWidget);
      expect(find.text('riverside_market'), findsOneWidget);
      expect(_date(tester).title, 'Saturday, December 26');
      expect(_date(tester).time, '9:00 AM to 3:00 PM');
      expect(find.text('Every Saturday until Apr 24, 2027'), findsOneWidget);
      expect(find.text('Riverside Community Hall'), findsOneWidget);
      expect(find.text('1180 Bow Trail, Calgary, AB'), findsOneWidget);
      expect(find.text('From the host: Indoors today'), findsOneWidget);
      expect(find.text('Will you be there?'), findsOneWidget);
      expect(_inReplyCard('18 attending'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ReplyCard),
          matching: find.byType(Face),
        ),
        findsNWidgets(3),
      );
      expect(find.text('leaf_ledger'), findsNothing);
      expect(find.text('About'), findsOneWidget);
      expect(
        find.text('Free parking behind the hall. Dogs on leads are welcome.'),
        findsOneWidget,
      );
      expect(find.text('Other dates'), findsOneWidget);
      expect(_inOtherDates('Sat, Jan 2, 2027'), findsOneWidget);
      expect(_inOtherDates('Hall closed for New Year'), findsOneWidget);
      expect(_inOtherDates('Cancelled'), findsOneWidget);
      expect(_inOtherDates('Sat, Jan 9, 2027'), findsOneWidget);
      expect(_inOtherDates('11 attending'), findsOneWidget);
      expect(_inOtherDates('10:00 AM to 3:00 PM'), findsOneWidget);
      expect(_inOtherDates('Show all 18 dates'), findsOneWidget);
    });

    testWidgets('event-yes', (tester) async {
      final app = _App(
        event: _market(
          first: _saturday(
            '2026-12-26',
            attending: 19,
            myReply: Reply.attending,
          ),
        ),
      );
      await _pump(tester, app);
      expect(find.text('You’re attending'), findsOneWidget);
      expect(_chosen(tester), Reply.attending);

      await _tap(tester, _inReplyCard('19 attending'));
      for (final person in _names.take(6)) {
        expect(find.text(person.username), findsOneWidget);
      }
      expect(find.text('member_1'), findsNothing);

      await _tap(tester, find.text('Show 13 more'));
      expect(find.text('member_13'), findsOneWidget);
      expect(find.textContaining('more'), findsNothing);

      await _tap(tester, _inReplyCard('19 attending'));
      expect(find.text('leaf_ledger'), findsNothing);
    });

    testWidgets('event-out', (tester) async {
      final app = _App(event: _market(), viewer: null);
      await _pump(tester, app);

      expect(find.byTooltip('Add to calendar'), findsOneWidget);
      expect(find.byTooltip('Share'), findsOneWidget);
      expect(find.byTooltip('More'), findsNothing);
      expect(
        find.text('Sign in to reply and see who’s attending.'),
        findsOneWidget,
      );
      await tester.tap(_inReplyCard('18 attending'));
      await _wait(tester);
      expect(find.byType(Face), findsOneWidget, reason: 'only the host’s');
      expect(app.api.callsTo('attendees'), isEmpty);
    });

    testWidgets('event-plain', (tester) async {
      final app = _App(
        event: aMockEvent(
          title: 'Cutting swap',
          repeatText: '',
          venue: 'Millwood Library, Room 2',
          address: '88 Millwood Road',
          upcoming: [
            aMockDate(
              'one',
              start: '2026-12-26T13:00',
              end: '2026-12-26T15:00',
              attending: 12,
            ),
          ],
        ),
      );
      await _pump(tester, app);
      expect(_date(tester).repeat, isNull);
      expect(find.textContaining('From the host'), findsNothing);
      expect(find.text('Other dates'), findsNothing);
      expect(find.text('Past dates'), findsNothing);
    });

    testWidgets('event-online', (tester) async {
      final app = _App(
        event: aMockEvent(
          title: 'Winter light for houseplants',
          online: true,
          onlineUrl: 'https://meet.example.com/winter?key=1',
          repeatText: '',
          upcoming: [
            aMockDate(
              'one',
              start: '2026-12-28T19:00',
              end: '2026-12-28T20:00',
            ),
          ],
        ),
      )..zone = 'America/Vancouver';
      await _pump(tester, app);
      expect(find.text('Online'), findsOneWidget);
      expect(_date(tester).time, '6:00 PM to 7:00 PM your time');

      await _tap(tester, find.text('Open the join link (meet.example.com)'));
      expect(app.opened, [Uri.parse('https://meet.example.com/winter?key=1')]);
    });

    testWidgets('event-dateoff', (tester) async {
      final app = _App(
        event: aMockEvent(
          upcoming: [_later[0], ..._later.skip(1)],
          next: _later[1],
        ),
        at: '/events/$_slug?date=2027-01-02',
      );
      await _pump(tester, app);
      expect(find.byTooltip('Add to calendar'), findsNothing);
      expect(find.byTooltip('Share'), findsOneWidget);
      final notice = tester.widget<Trouble>(find.byType(Trouble));
      expect(notice.title, 'This date is cancelled');
      expect(notice.lines, [
        'Hall closed for New Year',
        'The next one is on Saturday, January 9, 2027.',
      ]);
      expect(find.byType(ReplyButtons), findsNothing);
      expect(find.textContaining('From the host'), findsNothing);
      expect(app.api.callsTo('attendees'), isEmpty);
    });

    testWidgets('a whole event that is cancelled', (tester) async {
      await _pump(tester, _App(event: _market(status: EventStatus.cancelled)));
      final notice = tester.widget<Trouble>(find.byType(Trouble));
      expect(notice.title, 'This event is cancelled');
      expect(notice.lines, ['Anyone who was attending has been told.']);
      expect(find.byTooltip('Add to calendar'), findsNothing);
    });

    testWidgets('event-over', (tester) async {
      final past = _saturday('2026-12-19', attending: 22);
      final app = _App(
        event: aMockEvent(upcoming: [_dec26], past: [past]),
        at: '/events/$_slug?date=2026-12-19',
      );
      await _pump(tester, app);
      expect(find.text('This date is over'), findsOneWidget);
      expect(
        find.text('The next one is on Saturday, December 26.'),
        findsOneWidget,
      );
      expect(_inReplyCard('22 attending'), findsOneWidget);
      expect(find.byType(ReplyButtons), findsNothing);
      expect(find.byTooltip('Add to calendar'), findsNothing);
    });

    testWidgets('an event that is over lists its past dates', (tester) async {
      final app = _App(
        event: aMockEvent(
          past: [_saturday('2026-12-19'), _saturday('2026-12-12')],
        ),
      );
      await _pump(tester, app);
      expect(find.text('This event is over'), findsOneWidget);
      expect(find.text('Past dates'), findsOneWidget);
      expect(_inOtherDates('Sat, Dec 12'), findsOneWidget);
      expect(_inOtherDates('Sat, Dec 19'), findsNothing);
    });

    testWidgets('event-report', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _openReport(tester);
      expect(find.text('Report this event'), findsOneWidget);
      expect(
        [
          for (final row in tester.widgetList<PickRow>(find.byType(PickRow)))
            row.title,
        ],
        ['Spam', 'Wrong information', 'Unsafe', 'Something else'],
      );
      expect(find.text('Anything else we should know?'), findsOneWidget);

      await _tap(tester, find.text('Send report'));
      expect(find.text('Pick a reason.'), findsOneWidget);
      expect(app.api.callsTo('report'), isEmpty);
    });

    testWidgets('event-gone', (tester) async {
      final app = _App();
      await _pump(tester, app);
      expect(find.widgetWithText(AppBar, 'Event'), findsOneWidget);
      expect(find.text('Event not found'), findsOneWidget);
      expect(find.byTooltip('Share'), findsNothing);
      expect(app.shown, isNull);

      await _tap(tester, find.text('See all events'));
      expect(find.text('Tab /events'), findsOneWidget);
    });
  });

  group('loading', () {
    testWidgets('says so, then that it failed, and tries again', (
      tester,
    ) async {
      final app = _App();
      app.api.failures['detail'] = _down;
      final held = app.api.hold('detail');
      await _pump(tester, app);
      expect(find.bySemanticsLabel('Loading event'), findsOneWidget);

      held.complete();
      await _wait(tester);
      expect(find.text('This event didn’t load'), findsOneWidget);
      expect(find.text(_down.message), findsOneWidget);

      app.api
        ..failures.clear()
        ..detailResult = _market();
      await _tap(tester, find.text('Try again'));
      expect(find.text('Riverside Farmers Market'), findsOneWidget);
    });

    testWidgets('asks once, for the date it was opened with', (tester) async {
      final app = _App(event: _market(), at: '/events/$_slug?date=2027-01-09');
      await _pump(tester, app);
      expect(app.api.callsTo('detail').single.args, [_slug, '2027-01-09']);
      expect(_date(tester).title, 'Saturday, January 9, 2027');
    });

    testWidgets('a failed refresh keeps the event and says so', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app, height: 852);
      app.api.failures['detail'] = _down;
      await _pull(tester);
      expect(app.api.callsTo('detail'), hasLength(2));
      expect(find.text('Riverside Farmers Market'), findsOneWidget);
      expect(find.widgetWithText(SnackBar, _down.message), findsOneWidget);
    });

    testWidgets('a refresh asks for the date chosen, and the names too', (
      tester,
    ) async {
      final app = _App(event: _market());
      await _pump(tester, app, height: 852);
      await _tap(tester, _inOtherDates('Sat, Jan 9, 2027'));
      final before = app.api.callsTo('attendees').length;
      await _pull(tester);
      expect(app.api.callsTo('detail').last.args, [_slug, '2027-01-09']);
      expect(app.api.callsTo('attendees'), hasLength(before + 1));
    });

    testWidgets('an event gone at a refresh is not found, and announced', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final app = _App(event: _market());
      await _pump(tester, app, height: 852);
      app.api
        ..detailResult = null
        ..failures['attendees'] = _down;
      await _pull(tester);
      expect(find.text('Event not found'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        tester.getSemantics(find.text('Event not found')),
        matchesSemantics(
          label:
              'Event not found\n'
              'It may have been removed, or the link may be wrong.',
          isLiveRegion: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('another member signing in gets their own answer', (
      tester,
    ) async {
      final app = _App(event: _market(), at: '/events/$_slug?date=2027-01-09');
      await _pump(tester, app);
      app.signIn('ben');
      await _wait(tester);
      expect(app.api.callsTo('detail').map((call) => call.args), [
        [_slug, '2027-01-09'],
        [_slug, '2027-01-09'],
      ]);
      expect(_date(tester).title, 'Saturday, January 9, 2027');
    });

    // A date the server lists only when asked for.
    for (final (place, leave, comeBack) in [
      (
        'a page above',
        (_App app) => unawaited(app.router.push('/login')),
        (_App app) => app.router.pop(),
      ),
      (
        'another tab',
        (_App app) => app.router.go('/forum'),
        (_App app) => app.router.go('/events/$_slug?date=2027-06-05'),
      ),
    ]) {
      testWidgets('signing in on $place keeps an unlisted date', (
        tester,
      ) async {
        final app = _App(
          event: aMockEvent(
            upcoming: [_dec26, ..._later, _saturday('2027-06-05')],
            count: 90,
          ),
          viewer: null,
          at: '/events/$_slug?date=2027-06-05',
        );
        await _pump(tester, app);
        leave(app);
        await _wait(tester);
        app.signIn('amy');
        await _wait(tester);
        // Back from the browser that signed them in.
        tester.binding
          ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
          ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _wait(tester);
        comeBack(app);
        await _wait(tester);
        await _wait(tester);
        expect(app.api.callsTo('detail').map((call) => call.args.last), [
          '2027-06-05',
          '2027-06-05',
        ]);
        expect(_date(tester).title, 'Saturday, June 5, 2027');
      });
    }

    testWidgets('a date that ends while the page is open is read again', (
      tester,
    ) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      app.now = DateTime.utc(2026, 12, 27);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _wait(tester);
      expect(app.api.callsTo('detail'), hasLength(2));
      expect(find.byType(ReplyButtons), findsNothing);
    });
  });

  group('replying', () {
    testWidgets(
      'attending_signed_out_asks_to_sign_in_with_this_event_and_date',
      (tester) async {
        final app = _App(event: _market(), viewer: null);
        await _pump(tester, app);
        await _tap(tester, _inOtherDates('Sat, Jan 9, 2027'));
        await _press(tester, 'Attending');
        expect(
          find.text('From: /events/$_slug?date=2027-01-09'),
          findsOneWidget,
        );
        expect(app.sent, isEmpty);
      },
    );

    testWidgets('each date and each name is read once, on its own', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final app = _App(event: _market());
      await _pump(tester, app, height: 3000);
      await _tap(tester, _inReplyCard('18 attending'));
      expect(
        tester.getSemantics(_inOtherDates('Sat, Jan 9, 2027')).label,
        'Sat, Jan 9, 2027, 9:00 AM to 3:00 PM, 11 attending',
      );
      final names = app.api.attendeesResult.items.take(6);
      for (final MemberCard(:username) in names) {
        expect(tester.getSemantics(_inReplyCard(username)).label, username);
      }
      handle.dispose();
    });

    testWidgets('a new title is announced without the rest of the card', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, _App(event: _market(), viewer: null));
      expect(
        tester.getSemantics(find.text('Will you be there?')),
        matchesSemantics(label: 'Will you be there?', isLiveRegion: true),
      );
      handle.dispose();
    });

    testWidgets('a reply shows at once and then as the server has it', (
      tester,
    ) async {
      final app = _App(event: _market());
      app.api.replyResult = (attendingCount: 19, myReply: Reply.attending);
      await _pump(tester, app);
      final held = app.api.hold('reply');
      await _press(tester, 'Attending');
      expect(find.text('You’re attending'), findsOneWidget);
      expect(_inReplyCard('18 attending'), findsOneWidget);

      held.complete();
      await _wait(tester);
      expect(_inReplyCard('19 attending'), findsOneWidget);
      expect(app.sent, [Reply.attending]);
    });

    testWidgets('pressing_attending_again_withdraws', (tester) async {
      final app = _App(
        event: _market(
          first: _saturday(
            '2026-12-26',
            attending: 19,
            myReply: Reply.attending,
          ),
        ),
      );
      app.api.replyResult = (attendingCount: 18, myReply: null);
      await _pump(tester, app);
      await _press(tester, 'Attending');
      expect(app.sent, [null]);
      expect(find.text('Will you be there?'), findsOneWidget);
      expect(_inReplyCard('18 attending'), findsOneWidget);
    });

    testWidgets('one that fails goes back and says why under the buttons', (
      tester,
    ) async {
      final app = _App(event: _market());
      app.api.failures['reply'] = _down;
      await _pump(tester, app);
      await _press(tester, 'Attending');
      expect(find.text('Will you be there?'), findsOneWidget);
      expect(
        _inReplyCard('Your reply was not saved. ${_down.message}'),
        findsOneWidget,
      );
      expect(tester.takeAnnouncements().map((a) => a.message), [
        'Your reply was not saved. ${_down.message}',
      ]);
    });

    testWidgets('one that fails after moving on is told with its day', (
      tester,
    ) async {
      final app = _App(event: _market());
      app.api.failures['reply'] = _down;
      await _pump(tester, app);
      final held = app.api.hold('reply');
      await _press(tester, 'Attending');
      await _tap(tester, _inOtherDates('Sat, Jan 9, 2027'));
      held.complete();
      await _wait(tester);
      expect(
        find.descendant(
          of: find.byType(ReplyCard),
          matching: find.textContaining('Your reply was not saved.'),
        ),
        findsNothing,
      );
      expect(tester.takeAnnouncements().map((a) => a.message), [
        'Saturday, December 26: Your reply was not saved. ${_down.message}',
      ]);
    });

    testWidgets('a_date_cancelled_meanwhile_turns_the_card', (tester) async {
      final app = _App(event: _market());
      app.api.failures['reply'] = const EventFailure(
        FailureKind.refused,
        'This date was cancelled.',
        status: 409,
        code: 'date_cancelled',
      );
      await _pump(tester, app);
      app.api.detailResult = _market(
        first: _saturday(
          '2026-12-26',
          cancelled: true,
          note: 'Too cold to open',
        ),
      );
      await _press(tester, 'Attending');

      final notice = tester.widget<Trouble>(find.byType(Trouble));
      expect(notice.title, 'This date is cancelled');
      expect(notice.lines.first, 'Too cold to open');
      expect(_date(tester).title, 'Saturday, December 26');
      expect(app.address, '/events/$_slug?date=2026-12-26');
      expect(tester.takeAnnouncements().map((a) => a.message), [
        'This date was cancelled.',
      ]);
    });

    testWidgets('a date taken off meanwhile gives way to the next', (
      tester,
    ) async {
      final app = _App(event: _market());
      app.api.failures['reply'] = const EventFailure(
        FailureKind.gone,
        'Not found.',
        status: 404,
      );
      await _pump(tester, app);
      app.api.detailResult = aMockEvent(upcoming: _later);
      await _press(tester, 'Attending');
      expect(_date(tester).title, 'Saturday, January 9, 2027');
      const text = 'The date you replied to was taken off.';
      expect(_inReplyCard(text), findsOneWidget);

      await _tap(tester, _inOtherDates('Sat, Jan 16, 2027'));
      expect(find.text(text), findsNothing);
    });

    testWidgets('an_event_removed_meanwhile_shows_not_found', (tester) async {
      final app = _App(event: _market());
      app.api.failures['reply'] = const EventFailure(
        FailureKind.gone,
        'Not found.',
        status: 404,
      );
      await _pump(tester, app);
      app.api.detailResult = null;
      await _press(tester, 'Attending');
      expect(find.text('Event not found'), findsOneWidget);
    });
  });

  group('who is attending', () {
    testWidgets('comes in pages', (tester) async {
      final app = _App(event: _market());
      app.api
        ..attendeesResult = CursorPage(
          items: _names.take(8).toList(),
          next: 'p2',
        )
        ..attendeePages = {'p2': CursorPage(items: _names.skip(8).toList())};
      await _pump(tester, app);
      await _tap(tester, _inReplyCard('18 attending'));
      await _tap(tester, find.text('Show more'));
      expect(find.text('member_2'), findsOneWidget, reason: 'already loaded');
      expect(app.api.callsTo('attendees'), hasLength(1));

      app.api.failures['attendees'] = _down;
      await _tap(tester, find.text('Show more'));
      expect(find.text('The rest didn’t load.'), findsOneWidget);
      app.api.failures.clear();
      await _tap(tester, find.text('Try again'));
      expect(find.text('member_13'), findsOneWidget);
      expect(find.text('The rest didn’t load.'), findsNothing);
      expect(find.text('Show more'), findsNothing);
    });

    testWidgets('can fail and be asked for again', (tester) async {
      final app = _App(event: _market());
      app.api.failures['attendees'] = _down;
      await _pump(tester, app);
      await _tap(tester, _inReplyCard('18 attending'));
      expect(find.text('The names didn’t load.'), findsOneWidget);
      app.api.failures.clear();
      await _tap(tester, find.text('Try again'));
      expect(find.text('leaf_ledger'), findsOneWidget);
    });

    for (final (count, text) in [
      (0, 'No one has said they’re attending yet.'),
      (2, 'No names to show you here.'),
    ]) {
      testWidgets('says when there is no name of $count', (tester) async {
        final app = _App(
          event: _market(first: _saturday('2026-12-26', attending: count)),
        );
        app.api.attendeesResult = const CursorPage(items: []);
        await _pump(tester, app);
        await _tap(tester, _inReplyCard('$count attending'));
        expect(find.text(text), findsOneWidget);
      });
    }
  });

  group('another date', () {
    testWidgets('another_date_shows_at_once_without_loading', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app, height: 700);
      final row = _inOtherDates('Sat, Jan 9, 2027');
      await tester.ensureVisible(row);
      await tester.pump();
      await tester.tap(row);
      await tester.pump();
      expect(_date(tester).title, 'Saturday, January 9, 2027');
      expect(_inReplyCard('11 attending'), findsOneWidget);

      await _wait(tester);
      expect(app.api.callsTo('detail'), hasLength(1));
      expect(app.address, '/events/$_slug?date=2027-01-09');
      expect(_inOtherDates('Sat, Jan 9, 2027'), findsNothing);
      expect(_inOtherDates('Sat, Dec 26'), findsOneWidget);
      // At the top, with the date in focus.
      expect(
        tester.getTopLeft(find.text('Riverside Farmers Market')).dy,
        lessThan(300),
      );
      final focus = FocusManager.instance.primaryFocus?.context;
      expect(
        find.descendant(
          of: find.byElementPredicate((e) => e == focus),
          matching: find.byType(EventDateFact),
        ),
        findsOneWidget,
      );
    });

    testWidgets('moves a screen reader to the date', (tester) async {
      final handle = tester.ensureSemantics();
      final app = _App(event: _market());
      await _pump(tester, app);
      final events = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
        SystemChannels.accessibility,
        (message) async {
          events.add(message);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockDecodedMessageHandler<Object?>(
              SystemChannels.accessibility,
              null,
            ),
      );
      await _tap(tester, _inOtherDates('Sat, Jan 9, 2027'));
      final focused = events.whereType<Map<Object?, Object?>>().singleWhere(
        (event) => event['type'] == 'focus',
      );
      final node = tester.getSemantics(find.byType(EventDateFact));
      expect(focused['nodeId'], node.id);
      expect(node.label, contains('Saturday, January 9, 2027'));
      handle.dispose();
    });

    testWidgets('every date can be shown', (tester) async {
      final app = _App(event: _market());
      app.api.allDatesResult = [
        _dec26,
        ..._later,
        _saturday('2027-01-30', attending: 2),
        _saturday('2027-02-06', attending: 1),
      ];
      app.api.failures['allUpcomingDates'] = _down;
      await _pump(tester, app);
      await _tap(tester, find.text('Show all 18 dates'));
      expect(
        find.text('The rest didn’t load. ${_down.message}'),
        findsOneWidget,
      );

      app.api.failures.clear();
      await _tap(tester, find.text('Try again'));
      expect(_inOtherDates('Sat, Feb 6, 2027'), findsOneWidget);
      expect(find.textContaining('Show all'), findsNothing);
      expect(find.textContaining('didn’t load'), findsNothing);
    });

    testWidgets('the row says how the viewer replied', (tester) async {
      final app = _App(
        event: aMockEvent(
          upcoming: [
            _dec26,
            _saturday('2027-01-09', attending: 3, myReply: Reply.attending),
          ],
        ),
      );
      await _pump(tester, app);
      expect(_inOtherDates('Attending'), findsOneWidget);
      expect(_inOtherDates('3 attending'), findsNothing);
    });
  });

  group('what others wrote', () {
    testWidgets('a_javascript_link_is_not_a_link', (tester) async {
      final app = _App(
        event: aMockEvent(
          online: true,
          onlineUrl: 'javascript:alert(1)',
          externalUrl: 'javascript:alert(2)',
          upcoming: [_dec26],
        ),
      );
      await _pump(tester, app);
      expect(find.text('Online'), findsOneWidget);
      expect(find.textContaining('join link'), findsNothing);
      expect(find.textContaining('alert'), findsNothing);
    });

    testWidgets('a website is named by where it goes', (tester) async {
      final app = _App(
        event: aMockEvent(
          description: '',
          externalUrl: 'https://shop.example.com/a?b=c',
          upcoming: [_dec26],
        ),
      );
      app.browserOpens = false;
      await _pump(tester, app);
      expect(find.text('About'), findsOneWidget);
      await _tap(tester, find.text('shop.example.com'));
      expect(app.opened, [Uri.parse('https://shop.example.com/a?b=c')]);
      expect(find.text('Couldn’t open this link.'), findsOneWidget);
    });

    testWidgets('an in-person event can be joined online too', (tester) async {
      final app = _App(
        event: aMockEvent(
          onlineUrl: 'https://meet.example.com/a',
          upcoming: [_dec26],
        ),
      );
      await _pump(tester, app);
      expect(find.text('Riverside Community Hall'), findsOneWidget);
      expect(find.text('Also online'), findsOneWidget);
    });

    testWidgets('description_shows_html_as_typed', (tester) async {
      const typed = '<b>Free</b> cuttings & <script>alert(1)</script>';
      await _pump(
        tester,
        _App(
          event: aMockEvent(description: typed, upcoming: [_dec26]),
        ),
      );
      expect(find.text(typed), findsOneWidget);
    });
  });

  group('reporting', () {
    testWidgets('a_reported_event_hides_report_and_says_thanks', (
      tester,
    ) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _openReport(tester);
      await _tap(tester, find.text('Wrong information'));
      await tester.enterText(find.byType(TextField), '  Wrong hall  ');
      final held = app.api.hold('report');
      await _tap(tester, find.text('Send report'));
      // One request a press, and nothing to change meanwhile.
      await tester.tap(find.byType(PickRow).first);
      expect(
        tester.widgetList<PickRow>(find.byType(PickRow)).map((r) => r.onTap),
        everyElement(isNull),
      );
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);

      held.complete();
      await _wait(tester);
      expect(app.api.callsTo('report').single.args, [
        _slug,
        ReportReason.wrongInfo,
        'Wrong hall',
      ]);
      expect(find.text('Report this event'), findsNothing);
      expect(
        find.text('Thanks for the report. We’ll take a look.'),
        findsOneWidget,
      );
      expect(find.byTooltip('More'), findsNothing);
    });

    testWidgets('one that fails says so in the sheet', (tester) async {
      final app = _App(event: _market());
      app.api.failures['report'] = _down;
      await _pump(tester, app);
      await _openReport(tester);
      await _tap(tester, find.text('Spam'));
      await _tap(tester, find.text('Send report'));
      expect(find.text('Report this event'), findsOneWidget);
      expect(find.text(_down.message), findsOneWidget);
    });

    testWidgets('one of an event now gone closes and shows that', (
      tester,
    ) async {
      final app = _App(event: _market());
      app.api.failures['report'] = const EventFailure(
        FailureKind.gone,
        'Not found.',
        status: 404,
      );
      await _pump(tester, app);
      await _openReport(tester);
      await _tap(tester, find.text('Spam'));
      app.api.detailResult = null;
      await _tap(tester, find.text('Send report'));
      expect(find.text('Report this event'), findsNothing);
      expect(find.text('Event not found'), findsOneWidget);
    });

    testWidgets('is not for the host', (tester) async {
      await _pump(tester, _App(event: _market(), username: 'riverside_market'));
      expect(find.byTooltip('More'), findsNothing);
    });

    testWidgets('is not for one who has', (tester) async {
      await _pump(tester, _App(event: _market(hasReported: true)));
      expect(find.byTooltip('More'), findsNothing);
    });

    testWidgets('two presses at once send one', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _openReport(tester);
      await _tap(tester, find.text('Spam'));
      final held = app.api.hold('report');
      await tester.tap(find.text('Send report'));
      await tester.tap(find.text('Send report'));
      await _wait(tester);
      expect(app.api.callsTo('report'), hasLength(1));
      held.complete();
      await _wait(tester);
    });

    for (final (answer, failure) in [
      ('sent', null),
      ('gone', const EventFailure(FailureKind.gone, 'Gone.', status: 404)),
    ]) {
      testWidgets('an answer, $answer, as its sheet closes leaves the page', (
        tester,
      ) async {
        final app = _App(event: _market());
        if (failure != null) app.api.failures['report'] = failure;
        await _pump(tester, app);
        await _openReport(tester);
        await _tap(tester, find.text('Spam'));
        final held = app.api.hold('report');
        await _tap(tester, find.text('Send report'));
        app.signIn(null);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Report this event'), findsOneWidget);
        held.complete();
        await _wait(tester);
        await _wait(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('Report this event'), findsNothing);
        expect(find.text('Riverside Farmers Market'), findsOneWidget);
        expect(app.address, '/events/$_slug?date=2026-12-26');
      });
    }

    for (final (end, isSending, failure) in [
      ('a report sent', true, null),
      (
        'an event gone',
        true,
        const EventFailure(FailureKind.gone, 'Gone.', status: 404),
      ),
      ('signing out while sending', true, null),
      ('signing out', false, null),
    ]) {
      testWidgets('$end closes its sheet under another page', (tester) async {
        const thanks = 'Thanks for the report. We’ll take a look.';
        final signsOut = end.startsWith('signing out');
        final app = _App(event: _market());
        if (failure != null) app.api.failures['report'] = failure;
        await _pump(tester, app);
        await _openReport(tester);
        await _tap(tester, find.text('Spam'));
        final held = app.api.hold('report');
        if (isSending) await _tap(tester, find.text('Send report'));
        unawaited(app.router.push('/login'));
        await _wait(tester);

        if (failure != null) app.api.detailResult = null;
        if (signsOut) app.signIn(null);
        await _wait(tester);
        // A sign-out ends it without the answer, which then comes too late.
        if (signsOut) {
          expect(
            find.text('Report this event', skipOffstage: false),
            findsNothing,
          );
        }
        held.complete();
        await _wait(tester);
        expect(tester.takeException(), isNull);
        expect(app.address, '/login');
        expect(find.textContaining('From: '), findsOneWidget);
        expect(
          find.text(thanks),
          end == 'a report sent' ? findsOneWidget : findsNothing,
        );

        // Past the message's own time.
        for (var i = 0; i < 15; i++) {
          await _wait(tester);
        }
        app.router.pop();
        await _wait(tester);
        expect(find.text('Report this event'), findsNothing);
        expect(find.text(thanks), findsNothing);
        expect(app.address, '/events/$_slug?date=2026-12-26');
        expect(find.byTooltip('More'), findsNothing);
        expect(
          find.text(
            failure == null ? 'Riverside Farmers Market' : 'Event not found',
          ),
          findsOneWidget,
        );
      });
    }

    testWidgets('does not open once the session has ended', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _tap(tester, find.byTooltip('More'));
      app.signIn(null);
      await _wait(tester);
      await _tap(tester, find.text('Report'));
      expect(find.text('Report this event'), findsNothing);
    });

    testWidgets('its sheet closes when the session ends', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _openReport(tester);
      app.signIn(null);
      await _wait(tester);
      expect(find.text('Report this event'), findsNothing);
    });
  });

  group('sharing and the calendar', () {
    testWidgets('share_has_an_origin_rect', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _tap(tester, find.byTooltip('Share'));
      final (:uri, :origin) = app.shared.single;
      expect(uri, eventWebUri(_slug));
      expect(
        origin,
        tester.getRect(
          find.ancestor(
            of: find.byTooltip('Share'),
            matching: find.byType(IconButton),
          ),
        ),
      );
      expect(origin!.isEmpty, isFalse);
    });

    testWidgets('a date asked for is shared with the event', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _tap(tester, _inOtherDates('Sat, Jan 9, 2027'));
      await _tap(tester, find.byTooltip('Share'));
      expect(app.shared.single.uri, eventWebUri(_slug, date: '2027-01-09'));
    });

    testWidgets('a date that is not there is not shared', (tester) async {
      final app = _App(event: _market(), at: '/events/$_slug?date=nope');
      await _pump(tester, app);
      expect(_date(tester).title, 'Saturday, December 26');
      await _tap(tester, find.byTooltip('Share'));
      expect(app.shared.single.uri, eventWebUri(_slug));
    });

    final addToCalendar = find.byTooltip('Add to calendar');
    const iPhone = TargetPlatformVariant({TargetPlatform.iOS});
    const android = TargetPlatformVariant({TargetPlatform.android});
    const both = TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    });

    testWidgets('the calendar gets the date on screen', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _tap(tester, addToCalendar);
      final entry = app.calendar.single;
      expect(entry.title, 'Riverside Farmers Market');
      expect(entry.startsAt, DateTime.utc(2026, 12, 26, 15));
      expect(entry.endsAt, DateTime.utc(2026, 12, 26, 21));
      expect(entry.timezone, 'America/Edmonton');
      expect(entry.link, eventWebUri(_slug, date: '2026-12-26'));
      expect(app.opened, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    }, variant: both);

    testWidgets('the calendar gets another date once picked', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      await _tap(tester, _inOtherDates('Sat, Jan 16, 2027'));
      await _tap(tester, addToCalendar);
      final entry = app.calendar.single;
      expect(entry.startsAt, DateTime.utc(2027, 1, 16, 16));
      expect(entry.link, eventWebUri(_slug, date: '2027-01-16'));
    });

    const noAccess =
        'Couldn’t open your calendar. '
        'Check that calendar access is on in Settings.';

    testWidgets('an iPhone’s late no is a cancel, and says nothing', (
      tester,
    ) async {
      final app = _App(event: _market())
        ..onCalendar = () =>
            Future.delayed(const Duration(seconds: 2), () => false);
      await _pump(tester, app);
      await _tap(tester, addToCalendar);
      await tester.pump(const Duration(seconds: 2));
      await _wait(tester);
      expect(find.byType(SnackBar), findsNothing);

      await _tap(tester, addToCalendar);
      expect(app.calendar, hasLength(2));
      await tester.pump(const Duration(seconds: 2));
    }, variant: iPhone);

    testWidgets('an iPhone’s no at once is a refusal, and is said', (
      tester,
    ) async {
      final app = _App(event: _market())..onCalendar = () async => false;
      await _pump(tester, app, phone: smallLargeText, height: 568);
      await _tap(tester, addToCalendar);
      final message = find.text(noAccess);
      expect(message, findsOneWidget);
      expect(tester.takeException(), isNull);
      final box = tester.getRect(message);
      expect(box.left, greaterThanOrEqualTo(0));
      expect(box.right, lessThanOrEqualTo(320));
      expect(box.top, greaterThanOrEqualTo(0));
      expect(box.bottom, lessThanOrEqualTo(568));

      await _tap(tester, addToCalendar);
      expect(app.calendar, hasLength(2));
    }, variant: iPhone);

    testWidgets('a page closed with the calendar open leaves nothing', (
      tester,
    ) async {
      final app = _App(event: _market())
        ..onCalendar = () => Completer<bool>().future;
      await _pump(tester, app);
      await tester.tap(addToCalendar);
      // The test fails if a timer outlives the page.
      await tester.pumpWidget(const SizedBox.shrink());
      expect(app.calendar, hasLength(1));
    }, variant: iPhone);

    testWidgets('an Android phone’s no is a missing app', (tester) async {
      final app = _App(event: _market())..onCalendar = () async => false;
      await _pump(tester, app);
      await _tap(tester, addToCalendar);
      expect(find.text('Couldn’t find a calendar app.'), findsOneWidget);
    }, variant: android);

    testWidgets('a calendar that fails is said', (tester) async {
      final app = _App(event: _market())
        ..onCalendar = () async => throw PlatformException(code: 'no');
      await _pump(tester, app);
      await _tap(tester, addToCalendar);
      expect(find.text('Couldn’t open your calendar.'), findsOneWidget);

      await _tap(tester, addToCalendar);
      expect(app.calendar, hasLength(2));
    }, variant: both);

    testWidgets('two quick taps open one calendar', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      final answer = Completer<bool>();
      app.onCalendar = () => answer.future;
      await tester.tap(addToCalendar);
      await tester.tap(addToCalendar);
      expect(app.calendar, hasLength(1));

      // Android answers at once, before its calendar covers the page.
      answer.complete(true);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(addToCalendar);
      expect(app.calendar, hasLength(1));

      await tester.pump(const Duration(seconds: 1));
      await tester.tap(addToCalendar);
      expect(app.calendar, hasLength(2));
      await tester.pump();
    }, variant: both);

    for (final (how, end) in <(String, void Function(Completer<bool>))>[
      ('opens', (answer) => answer.complete(true)),
      ('says no', (answer) => answer.complete(false)),
      ('fails', (answer) => answer.completeError(StateError('no'))),
    ]) {
      testWidgets('a page closed before the calendar $how', (tester) async {
        final app = _App(event: _market());
        await _pump(tester, app);
        final answer = Completer<bool>();
        app.onCalendar = () => answer.future;
        await tester.tap(addToCalendar);
        app.router.go('/events');
        await _wait(tester);
        expect(find.byType(EventScreen), findsNothing);

        end(answer);
        await _wait(tester);
        expect(tester.takeException(), isNull);
        expect(find.byType(SnackBar), findsNothing);
      }, variant: both);
    }
  });

  group('shownEventProvider', () {
    testWidgets('holds the event and the date on screen', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      expect(app.shown, (slug: _slug, date: '2026-12-26'));
      await _tap(tester, _inOtherDates('Sat, Jan 9, 2027'));
      expect(app.shown, (slug: _slug, date: '2027-01-09'));

      app.router.go('/events');
      await _wait(tester);
      expect(app.shown, isNull);
    });

    testWidgets('is empty under another page or another tab', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      unawaited(app.router.push('/login'));
      await _wait(tester);
      expect(app.shown, isNull);
      app.router.pop();
      await _wait(tester);
      expect(app.shown, (slug: _slug, date: '2026-12-26'));

      app.router.go('/forum');
      await _wait(tester);
      expect(app.shown, isNull);
    });

    for (final (how, at) in [
      ('without a date', '/events/$_slug'),
      ('for a date that is gone', '/events/$_slug?date=nope'),
    ]) {
      testWidgets('opened $how, it keeps the date it shows', (tester) async {
        final app = _App(event: _market(), at: at);
        await _pump(tester, app, height: 852);
        const kept = (slug: _slug, date: '2026-12-26');
        void expectKept() {
          expect(_date(tester).title, 'Saturday, December 26');
          expect(app.shown, kept);
          expect(app.address, '/events/$_slug?date=2026-12-26');
        }

        expectKept();
        expect(app.api.callsTo('detail'), hasLength(1));

        // The next one is January 9 now.
        app.api.detailResult = _market(
          first: _saturday('2026-12-26', cancelled: true),
        );
        final event = app.container.read(
          eventDetailProvider(_slug, 'amy').notifier,
        );
        await event.refreshAsAsked();
        await _wait(tester);
        expectKept();
        expect(find.text('This date is cancelled'), findsOneWidget);
        expect(app.api.callsTo('detail').last.args, [_slug, '2026-12-26']);

        await _pull(tester);
        expectKept();
        // A link without a date would open another one.
        await _tap(tester, find.byTooltip('Share'));
        expect(app.shared.single.uri, eventWebUri(_slug, date: '2026-12-26'));

        // Taken off entirely, it gives way, and that one is kept.
        app.api.detailResult = aMockEvent(upcoming: _later);
        await event.refresh('2026-12-26');
        await _wait(tester);
        expect(_date(tester).title, 'Saturday, January 9, 2027');
        expect(app.shown, (slug: _slug, date: '2027-01-09'));
        expect(app.address, '/events/$_slug?date=2027-01-09');
      });
    }

    for (final isPushed in [false, true]) {
      testWidgets('keeping its date leaves the page as it is, '
          '${isPushed ? 'pushed' : 'gone to'}', (tester) async {
        final app = _App(event: _market(), at: '/events');
        await _pump(tester, app, height: 852);
        final answer = app.api.hold('detail');
        if (isPushed) {
          unawaited(app.router.push('/events/$_slug'));
        } else {
          app.router.go('/events/$_slug');
        }
        await _wait(tester);
        final page = tester.state(find.byType(EventScreen));
        answer.complete();
        await _wait(tester);
        await _wait(tester);
        expect(app.address, '/events/$_slug?date=2026-12-26');
        expect(tester.state(find.byType(EventScreen)), same(page));
        app.router.pop();
        await _wait(tester);
        expect(find.byType(EventScreen), findsNothing);
        expect(find.text('Tab /events'), findsOneWidget);
      });
    }

    testWidgets('a date it did not know is gone from the address once '
        'back in view', (tester) async {
      final app = _App(event: _market());
      final answer = app.api.hold('detail');
      await _pump(tester, app);
      unawaited(app.router.push('/login'));
      await _wait(tester);
      answer.complete();
      await _wait(tester);
      expect(app.address, startsWith('/login'));
      app.router.pop();
      await _wait(tester);
      await _wait(tester);
      expect(app.shown, (slug: _slug, date: '2026-12-26'));
      expect(app.address, '/events/$_slug?date=2026-12-26');
    });

    testWidgets('is the top one of two', (tester) async {
      final app = _App(event: _market());
      await _pump(tester, app);
      unawaited(app.router.push('/events/$_slug?date=2027-01-09'));
      await _wait(tester);
      expect(app.shown, (slug: _slug, date: '2027-01-09'));
      app.router.pop();
      await _wait(tester);
      expect(app.shown, (slug: _slug, date: '2026-12-26'));
    });
  });

  group('fits_at_320_and_200_percent', () {
    final states =
        <String, (_App Function(), Future<void> Function(WidgetTester)?)>{
          'an event with its names open': (
            () => _App(event: _market()),
            (tester) => _tap(tester, _inReplyCard('18 attending')),
          ),
          'signed out': (() => _App(event: _market(), viewer: null), null),
          'a cancelled date': (
            () => _App(event: _market(), at: '/events/$_slug?date=2027-01-02'),
            null,
          ),
          'online, with long links': (
            () => _App(
              event: aMockEvent(
                title: 'Winterlightforhouseplantsandothertenderperennials',
                online: true,
                host: 'a_member_with_a_very_long_name_indeed',
                onlineUrl:
                    'https://a-very-long-name-for-a-meeting-site.example.com',
                externalUrl:
                    'https://a-very-long-name-for-a-shop.example.com/x',
                upcoming: [_dec26],
              ),
            ),
            null,
          ),
          'loading': (() => _App()..api.hold('detail'), null),
          'failed': (() => _App()..api.failures['detail'] = _down, null),
          'gone': (_App.new, null),
          'the report sheet': (() => _App(event: _market()), _openReport),
        };
    for (final phone in testPhones) {
      for (final MapEntry(:key, value: (make, act)) in states.entries) {
        testWidgets('$key, ${phoneName(phone)}', (tester) async {
          final sheet = key == 'the report sheet';
          await _pump(tester, make(), phone: phone, height: sheet ? 700 : 5000);
          await act?.call(tester);
          // Past the ripple of the press, which the contrast check would read.
          await tester.pump(const Duration(seconds: 1));
          expect(tester.takeException(), isNull);
          await expectAccessible(tester);
        });
      }
    }

    for (final brightness in Brightness.values) {
      testWidgets('the count is readable on every part of its card, '
          '${brightness.name}', (tester) async {
        await _pump(
          tester,
          _App(event: _market()),
          phone: (width: 393.0, scale: 1.0, brightness: brightness),
        );
        final count = _inReplyCard('18 attending');
        final canopy = tester.element(count).canopy;
        final ink = tester.widget<Text>(count).style!.color!;
        for (final fill in canopy.gradCard) {
          for (final ground in [fill, Color.alphaBlend(canopy.sweep, fill)]) {
            final (a, b) = (
              ink.computeLuminance() + 0.05,
              ground.computeLuminance() + 0.05,
            );
            expect(a > b ? a / b : b / a, greaterThanOrEqualTo(4.5));
          }
        }
      });
    }

    for (final (width, scale, wraps) in [
      (320.0, 1.0, true),
      (320.0, 2.0, true),
      (393.0, 1.0, false),
      (900.0, 2.0, false),
    ]) {
      testWidgets('the count is near its title, $width wide, ${scale}x', (
        tester,
      ) async {
        await _pump(
          tester,
          _App(event: _market()),
          phone: (width: width, scale: scale, brightness: Brightness.light),
          height: 5000,
        );
        final title = tester.getRect(find.text('Will you be there?'));
        final count = tester.getRect(_inReplyCard('18 attending'));
        if (wraps) {
          expect(count.top - title.bottom, inInclusiveRange(8, 18));
        } else {
          expect(
            count.center.dy,
            moreOrLessEquals(title.center.dy, epsilon: 1),
          );
        }
        final press = find.ancestor(
          of: _inReplyCard('18 attending'),
          matching: find.byType(InkWell),
        );
        expect(tester.getSize(press).height, greaterThanOrEqualTo(48));
      });
    }

    testWidgets('a long word of the title is not broken', (tester) async {
      await _pump(
        tester,
        _App(
          event: aMockEvent(title: 'Greenhouse open hours', upcoming: [_dec26]),
        ),
        phone: smallLargeText,
      );
      final title = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text('Greenhouse open hours'),
          matching: find.byType(RichText),
        ),
      );
      final word = title.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 'Greenhouse'.length),
      );
      expect(word.map((box) => box.top).toSet(), hasLength(1));
    });

    testWidgets('the report field says all of what it is for', (tester) async {
      await _pump(
        tester,
        _App(event: _market()),
        phone: smallLargeText,
        height: 2000,
      );
      await _openReport(tester);
      final label = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text('Anything else we should know?'),
          matching: find.byType(RichText),
        ),
      );
      expect(label.didExceedMaxLines, isFalse);
      expect(label.size.height, greaterThan(40), reason: 'on two lines');
    });
  });
}
