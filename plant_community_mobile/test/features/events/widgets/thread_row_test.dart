// An event's forum thread, on its page.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/services/event_photos.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/widgets/event_parts.dart';
import 'package:plant_community_mobile/features/events/widgets/event_sheets.dart';
import 'package:plant_community_mobile/features/events/widgets/event_words.dart';
import 'package:plant_community_mobile/features/events/widgets/form_fields.dart';
import 'package:plant_community_mobile/features/events/widgets/other_dates.dart';
import 'package:plant_community_mobile/features/events/widgets/photo_notice.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_card.dart';
import 'package:plant_community_mobile/features/events/widgets/thread_row.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/shared/widgets/canopy_notice.dart';

import '../support/event_builders.dart';
import '../support/form_app.dart';
import '../support/host_market.dart';
import '../support/phone_matrix.dart';

const _start = 'Create a forum thread';
const _wait = 'Thread awaiting approval';
const _hidden = 'Thread hidden by a moderator';
const _talk = 'Talk about it in the forum';
const _failed = 'The forum thread wasn’t created';
const _unsure =
    'We couldn’t confirm that the thread was created. Check your connection, '
    'then try again.';
const _over = 'This event is over, so it can’t get a forum thread.';
const _off = 'This event is cancelled, so it can’t get a forum thread.';
const _unseen = 'This event already has a thread, in a forum you can’t see.';

EventDetail _with(DiscussionState? state) =>
    market(discussion: state == null ? null : aThread(state));

FormApp _app([DiscussionState? state = DiscussionState.available]) =>
    hostApp(event: _with(state))..forum.categories = someForums;

/// [text] on the page, not in a sheet over it.
Finder _inRow(String text) =>
    find.descendant(of: find.byType(ThreadRow), matching: find.text(text));

const _liveWithoutThread =
    'Your event is live. The forum thread wasn’t created.';

/// What the notice at the top of the page says.
String _top(WidgetTester tester) => tester
    .widget<CanopyNotice>(
      find.descendant(
        of: find.byType(PhotoNotice),
        matching: find.byType(CanopyNotice),
      ),
    )
    .message;

RowBox _row(WidgetTester tester) => tester.widget(find.byType(RowBox));

FormPick _forum(WidgetTester tester) => tester.widget(field('Forum'));

Future<void> _open(WidgetTester tester) => press(tester, _inRow(_start));

Future<void> _create(WidgetTester tester) =>
    press(tester, inSheet('Create thread'));

/// Opens the sheet, picks the first forum and sends it.
Future<void> _send(WidgetTester tester) async {
  await _open(tester);
  await pick(tester, 'Forum', 'Local meetups');
  await _create(tester);
}

/// Publishes an event whose thread fails, and lands on its page.
Future<FormApp> _publishFailing(WidgetTester tester) async {
  final app = _app();
  app.api.createResult = CreatedEvent(
    _with(DiscussionState.available),
    threadError: const ThreadError(code: 'failed', message: 'x'),
  );
  await pumpForm(tester, app, height: 2600);
  await fillIn(tester);
  await press(tester, field('Create forum thread'));
  await pick(tester, 'Forum', 'Introductions');
  await press(tester, find.text('Publish event'));
  expect(app.router.state.uri.path, eventPath(slug));
  return app;
}

/// Has the forum's home and the forum [slug] open behind the page, and gives
/// what they have asked for since this was last called.
List<int> Function() _watchForum(FormApp app, String slug) {
  app.container
    ..listen(categoriesProvider('amy'), (_, _) {})
    ..listen(homeRecentTopicsProvider('amy'), (_, _) {})
    ..listen(communityStatsProvider, (_, _) {})
    ..listen(boardTopicsProvider(slug, 'amy'), (_, _) {});
  List<int> asked() => [
    app.forum.fetchCategoriesCalls,
    app.forum.recentTopicsLimits.length,
    app.forum.communityStatsCalls,
    app.forum.fetchTopicsCalls,
  ];
  var before = [0, 0, 0, 0];
  return () {
    final now = asked();
    final since = [for (final (i, n) in now.indexed) n - before[i]];
    before = now;
    return since;
  };
}

void main() {
  setUpAll(loadAppFonts);

  group('the mockups', () {
    testWidgets('talk-start', (tester) async {
      await openHosted(tester, _app());
      final row = _row(tester);
      expect(row.title, _start);
      expect(row.subtitle, 'Give people a place to ask questions');
      expect(row.icon, LucideIcons.messagesSquare);
      expect(row.trail, LucideIcons.plus);
      final top = tester.getTopLeft(find.byType(RowBox)).dy;
      expect(top - tester.getBottomLeft(find.byType(ReplyCard)).dy, 14);
      expect(
        tester.getTopLeft(find.byType(EventAbout)).dy,
        greaterThan(tester.getBottomLeft(find.byType(RowBox)).dy),
      );
    });

    testWidgets('talk-pick', (tester) async {
      final app = _app();
      app.api.threadResult = _with(DiscussionState.open);
      await openHosted(tester, app);
      await _open(tester);
      expect(inSheet(_start), findsOneWidget);
      expect(
        inSheet(
          'It opens with your event’s name and description, and shows the '
          'event with its reply buttons.',
        ),
        findsOneWidget,
      );
      expect(inSheet('Back'), findsOneWidget);
      expect(_forum(tester).value, '');
      await pick(tester, 'Forum', 'Local meetups');
      expect(_forum(tester).value, 'Local meetups');
      await _create(tester);
      expect(argsOf(app, 'startThread'), [
        [slug, 'local-meetups'],
      ]);
      expect(sheet, findsNothing);
      expect(_inRow(_talk), findsOneWidget);
    });

    testWidgets('talk-wait', (tester) async {
      await openHosted(tester, _app(DiscussionState.pending));
      final row = _row(tester);
      expect(row.title, _wait);
      expect(
        row.subtitle,
        'A moderator checks it first. Only you see this. Your event is live.',
      );
      expect(row.icon, LucideIcons.clock);
      expect(row.trail, isNull);
      expect(row.onTap, isNull);
    });

    testWidgets('talk-fail', (tester) async {
      await _publishFailing(tester);
      final notice = find.descendant(
        of: find.byType(ThreadRow),
        matching: find.byType(Trouble),
      );
      expect(tester.widget<Trouble>(notice).title, _failed);
      expect(tester.widget<Trouble>(notice).lines, [
        'Your event is live. Something went wrong with the thread, so try it '
            'again.',
      ]);
      expect(_inRow('Try again'), findsOneWidget);
      expect(_inRow(_start), findsNothing);
    });

    testWidgets('talk-hidden', (tester) async {
      await openHosted(tester, _app(DiscussionState.hidden));
      final row = _row(tester);
      expect(row.title, _hidden);
      expect(row.subtitle, 'Only you see this. Your event is still live.');
      expect(row.icon, LucideIcons.messagesSquare);
      expect(row.onTap, isNull);
    });
  });

  testWidgets('an open thread shows to everyone, and opens', (tester) async {
    for (final viewer in ['amy', null]) {
      final app = hostApp(
        event: market(
          canEdit: false,
          discussion: aThread(DiscussionState.open),
        ),
        username: 'mossy_window',
      )..signIn(viewer);
      await openHosted(tester, app);
      expect(_row(tester).subtitle, 'Local meetups, 2 replies');
      expect(_row(tester).trail, LucideIcons.chevronRight);
      await press(tester, _inRow(_talk));
      expect(app.at, '/forum/topics/42');
      await tester.pumpWidget(const SizedBox());
      // The topic's own page, which nothing answers here.
      await tester.pump(const Duration(minutes: 1));
    }
  });

  testWidgets('replies are counted in words', (tester) async {
    for (final (count, text) in [
      (0, '0 replies'),
      (1, '1 reply'),
      (1204, '1,204 replies'),
    ]) {
      final app = hostApp(
        event: market(
          discussion: aThread(DiscussionState.open, replies: count),
        ),
      );
      await openHosted(tester, app);
      expect(_row(tester).subtitle, 'Local meetups, $text');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('only_the_host_sees_a_waiting_thread', (tester) async {
    for (final state in DiscussionState.values) {
      if (state == DiscussionState.open) continue;
      // Staff can edit it, and it is not theirs.
      for (final canEdit in [true, false]) {
        await openHosted(
          tester,
          hostApp(
            event: market(canEdit: canEdit, discussion: aThread(state)),
            username: 'a_moderator',
          ),
        );
        expect(find.byType(EventAbout), findsOneWidget);
        expect(find.byType(RowBox), findsNothing, reason: state.name);
        await tester.pumpWidget(const SizedBox());
      }
    }
  });

  testWidgets('an_odd_address_hides_the_row', (tester) async {
    await openHosted(
      tester,
      hostApp(
        event: market(
          discussion: aThread(DiscussionState.open, url: '/forum/local'),
        ),
      ),
    );
    expect(find.byType(EventAbout), findsOneWidget);
    expect(find.byType(RowBox), findsNothing);
  });

  testWidgets('an event with nothing to say of a thread', (tester) async {
    await openHosted(tester, _app(null));
    expect(find.byType(RowBox), findsNothing);
  });

  testWidgets('a_failed_thread_says_the_event_is_live', (tester) async {
    final app = await _publishFailing(tester);
    // The box can be below the first screen, so the top says it too.
    expect(_top(tester), _liveWithoutThread);
    expect(_inRow(_failed), findsOneWidget);
    app.api.threadResult = _with(DiscussionState.pending);

    await press(tester, _inRow('Try again'));
    // As it was picked in the form.
    expect(_forum(tester).value, 'Introductions');
    await _create(tester);
    expect(argsOf(app, 'startThread'), [
      [slug, 'introductions'],
    ]);
    expect(_inRow(_failed), findsNothing);
    expect(_inRow(_wait), findsOneWidget);
    expect(_top(tester), 'Your event is live.');
  });

  testWidgets('a photo that fails too is still told at the top', (
    tester,
  ) async {
    final app = await _publishFailing(tester);
    app.api.failures['setCover'] = lost;
    await app.container.read(eventPhotosProvider.notifier).sender()(
      slug,
      const PhotoChange.to('/photos/one.jpg'),
    );
    await settle(tester);
    // Its "Try again" is for the photo: the thread's is in its own box.
    final photo = tester.widget<Trouble>(
      find.descendant(
        of: find.byType(PhotoNotice),
        matching: find.byType(Trouble),
      ),
    );
    expect(photo.title, 'Your event is live');
    expect(photo.lines, [
      'The photo wasn’t added. Check your connection and try again.',
      'The forum thread wasn’t created.',
    ]);
    expect(photo.action, 'Try again');
    expect(_inRow(_failed), findsOneWidget);

    await press(tester, find.text('Skip the photo'));
    expect(_top(tester), _liveWithoutThread);
  });

  testWidgets('the failure is gone after leaving the page', (tester) async {
    final app = await _publishFailing(tester);
    app.api.detailResult = _with(DiscussionState.available);
    await backToList(tester);
    app.router.push(eventPath(slug)).ignore();
    await settle(tester);
    expect(_inRow(_failed), findsNothing);
    expect(find.byType(CanopyNotice), findsNothing);
    expect(_inRow(_start), findsOneWidget);
    await _open(tester);
    expect(_forum(tester).value, '');
  });

  testWidgets('the failure ends once there is a thread', (tester) async {
    final app = await _publishFailing(tester);
    app.api.detailResult = _with(DiscussionState.open);
    await tester.fling(find.byType(EventAbout), const Offset(0, 600), 2000);
    await settle(tester);
    await settle(tester);
    expect(_inRow(_failed), findsNothing);
    expect(_inRow(_talk), findsOneWidget);
    expect(_top(tester), 'Your event is live.');
  });

  testWidgets('starting one changes nothing else on the page', (tester) async {
    final app = _app();
    // An answer lists only some dates.
    app.api.threadResult = aMockEvent(
      canEdit: true,
      upcoming: [saturday(dec26)],
      count: 18,
      discussion: aThread(DiscussionState.pending),
    );
    await openHosted(tester, app, date: jan9);
    final before = tester.widget<OtherDates>(find.byType(OtherDates));
    await _send(tester);
    final after = tester.widget<OtherDates>(find.byType(OtherDates));
    expect(after.shown, before.shown);
    expect(after.event.upcomingDates, hasLength(5));
    expect(_inRow(_wait), findsOneWidget);
  });

  testWidgets('the thread is announced as its row has it', (tester) async {
    for (final (state, title) in [
      (DiscussionState.open, _talk),
      (DiscussionState.pending, _wait),
    ]) {
      final app = _app()..api.threadResult = _with(state);
      await openHosted(tester, app);
      await _open(tester);
      await pick(tester, 'Forum', 'Local meetups');
      tester.takeAnnouncements();
      await _create(tester);
      expect(tester.takeAnnouncements().map((a) => a.message), [title]);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('so is one found after no answer, and nothing on Back', (
    tester,
  ) async {
    final app = _app()..api.failures['startThread'] = lost;
    await openHosted(tester, app);
    await _open(tester);
    tester.takeAnnouncements();
    await press(tester, inSheet('Back'));
    expect(tester.takeAnnouncements(), isEmpty);

    await _open(tester);
    await pick(tester, 'Forum', 'Local meetups');
    tester.takeAnnouncements();
    app.api.detailResult = _with(DiscussionState.pending);
    await _create(tester);
    expect(tester.takeAnnouncements().map((a) => a.message), [_wait]);
  });

  testWidgets('a refusal is announced once', (tester) async {
    final app = _app()..api.failures['startThread'] = conflict('not_live');
    await openHosted(tester, app);
    app.api.detailResult = market(isOff: true);
    await _open(tester);
    await pick(tester, 'Forum', 'Local meetups');
    tester.takeAnnouncements();
    await _create(tester);
    expect(tester.takeAnnouncements().map((a) => a.message), [_off]);
  });

  testWidgets('the page can close with the thread on its way', (tester) async {
    final app = _app();
    final held = app.api.hold('startThread');
    app.api.threadResult = _with(DiscussionState.open);
    await openHosted(tester, app);
    await _open(tester);
    await pick(tester, 'Forum', 'Local meetups');
    await tester.tap(inSheet('Create thread'));
    await tester.pump();
    app.router.go(AppRoutes.events);
    await settle(tester);
    expect(find.byType(ThreadRow), findsNothing);
    held.complete();
    await settle(tester);
    expect(tester.takeException(), isNull);

    app.api.detailResult = app.api.threadResult;
    app.router.push(eventPath(slug)).ignore();
    await settle(tester);
    expect(_inRow(_talk), findsOneWidget);
  });

  testWidgets('a forum closed since is not offered after its refusal', (
    tester,
  ) async {
    final app = _app();
    await openHosted(tester, app);
    await _open(tester);
    await pick(tester, 'Forum', 'Local meetups');
    app.forum.categories = [
      aForumCategory('Community', const [('introductions', 'Introductions')]),
    ];
    app.api.failures['startThread'] = const EventFailure(
      FailureKind.refused,
      'x',
      status: 400,
      fields: {'forum': 'Pick another.'},
    );
    await _create(tester);
    expect(_forum(tester).error, 'Pick another.');
    expect(_forum(tester).value, 'Local meetups');
    await press(tester, field('Forum'));
    expect(
      [
        for (final row in tester.widgetList<PickRow>(find.byType(PickRow)))
          row.title,
      ],
      ['Introductions'],
    );
  });

  testWidgets('the sheet can close while the forums are asked for again', (
    tester,
  ) async {
    final app = _app()
      ..forum.categoriesError = ApiException('no', statusCode: 403);
    await openHosted(tester, app);
    await _open(tester);
    final gate = app.forum.fetchCategoriesGate = Completer<void>();
    app.forum.categoriesError = null;
    await press(tester, inSheet('Try again'));
    await press(tester, inSheet('Back'));
    expect(sheet, findsNothing);
    gate.complete();
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a forum has to be picked', (tester) async {
    final app = _app();
    await openHosted(tester, app);
    await _open(tester);
    await _create(tester);
    expect(_forum(tester).error, 'Pick a forum for the thread.');
    expect(app.api.callsTo('startThread'), isEmpty);
    await pick(tester, 'Forum', 'Introductions');
    expect(_forum(tester).error, isNull);
  });

  testWidgets('a forum that is refused can be changed', (tester) async {
    final app = _app();
    await openHosted(tester, app);
    await _open(tester);
    await pick(tester, 'Forum', 'Local meetups');
    for (final (failure, text) in [
      (
        const EventFailure(
          FailureKind.refused,
          'x',
          status: 400,
          fields: {'forum': 'Pick another.'},
        ),
        'Pick another.',
      ),
      (conflict('failed', 'Not in that forum.'), 'Not in that forum.'),
    ]) {
      app.api.failures['startThread'] = failure;
      await _create(tester);
      expect(_forum(tester).error, text);
      expect(_forum(tester).value, 'Local meetups');
    }
    app.api
      ..failures.clear()
      ..threadResult = _with(DiscussionState.open);
    await pick(tester, 'Forum', 'Introductions');
    expect(_forum(tester).error, isNull);
    await _create(tester);
    expect(_inRow(_talk), findsOneWidget);
  });

  testWidgets('without forums the sheet says so', (tester) async {
    final app = _app()
      ..forum.categoriesError = ApiException('no', statusCode: 403);
    await openHosted(tester, app);
    await _open(tester);
    expect(inSheet('The forums didn’t load.'), findsOneWidget);
    app.forum
      ..categoriesError = null
      ..categories = [];
    await press(tester, inSheet('Try again'));
    expect(inSheet('There’s no forum you can post in.'), findsOneWidget);
    await _create(tester);
    expect(_forum(tester).error, isNull);
  });

  testWidgets('a refusal that can be tried again stays in the sheet', (
    tester,
  ) async {
    final app = _app()..api.failures['startThread'] = busy('x');
    await openHosted(tester, app);
    await _send(tester);
    expect(
      inSheet(
        'You’ve started several threads in the last hour, so try this one '
        'later.',
      ),
      findsOneWidget,
    );
    expect(app.api.callsTo('detail'), hasLength(1));
  });

  testWidgets('one without an answer is looked for', (tester) async {
    final app = _app()..api.failures['startThread'] = lost;
    await openHosted(tester, app);
    await _send(tester);
    // Not there: it can be tried again.
    expect(app.api.callsTo('detail'), hasLength(2));
    expect(inSheet(_unsure), findsOneWidget);

    app.api.failures['detail'] = lost;
    await _create(tester);
    expect(inSheet(_unsure), findsOneWidget);

    app.api
      ..failures.remove('detail')
      ..detailResult = _with(DiscussionState.pending);
    await _create(tester);
    expect(sheet, findsNothing);
    expect(_inRow(_wait), findsOneWidget);
  });

  group('the forum, open behind it, is read again', () {
    /// Fills in a new event, with a thread in Introductions if [thread].
    Future<(FormApp, List<int> Function())> fill(
      WidgetTester tester, {
      bool thread = true,
      ThreadError? error,
    }) async {
      final app = _app();
      app.api.createResult = CreatedEvent(
        _with(error == null ? DiscussionState.open : DiscussionState.available),
        threadError: error,
      );
      final since = _watchForum(app, 'introductions');
      await pumpForm(tester, app, height: 2600);
      await fillIn(tester);
      if (thread) {
        await press(tester, field('Create forum thread'));
        await pick(tester, 'Forum', 'Introductions');
      }
      since();
      return (app, since);
    }

    testWidgets('after publishing with a thread', (tester) async {
      final (app, since) = await fill(tester);
      await press(tester, find.text('Publish event'));
      expect(app.router.state.uri.path, eventPath(slug));
      expect(since(), [1, 1, 1, 1]);
    });

    testWidgets('which neither delays nor fails the publishing', (
      tester,
    ) async {
      final (app, since) = await fill(tester);
      app.forum
        ..categoriesError = ApiException('No.')
        ..recentTopicsError = ApiException('No.')
        ..topicsError = ApiException('No.');
      await press(tester, find.text('Publish event'));
      expect(app.router.state.uri.path, eventPath(slug));
      expect(_top(tester), 'Your event is live.');
      expect(since().first, greaterThan(0));
      // Each is tried again later, on a timer.
      await tester.pumpWidget(const SizedBox());
      app.container.dispose();
    });

    testWidgets('but not after publishing without one', (tester) async {
      final (app, since) = await fill(tester, thread: false);
      await press(tester, find.text('Publish event'));
      expect(app.router.state.uri.path, eventPath(slug));
      expect(since(), [0, 0, 0, 0]);
    });

    testWidgets('nor when its thread failed, until "Try again" makes it', (
      tester,
    ) async {
      final (app, since) = await fill(
        tester,
        error: const ThreadError(code: 'failed', message: 'x'),
      );
      await press(tester, find.text('Publish event'));
      expect(app.router.state.uri.path, eventPath(slug));
      expect(since(), [0, 0, 0, 0]);

      app.api.threadResult = _with(DiscussionState.open);
      await press(tester, _inRow('Try again'));
      // The sheet asks for the forums itself.
      since();
      await _create(tester);
      expect(_inRow(_talk), findsOneWidget);
      expect(since(), [1, 1, 1, 1]);
    });

    for (final (name, isLost) in [
      ('after one is started later', false),
      ('after one is found that nothing said was started', true),
    ]) {
      testWidgets(name, (tester) async {
        final app = _app();
        final since = _watchForum(app, 'introductions');
        await openHosted(tester, app);
        if (isLost) app.api.failures['startThread'] = lost;
        app.api
          ..threadResult = _with(DiscussionState.open)
          ..detailResult = _with(DiscussionState.open);
        await _open(tester);
        await pick(tester, 'Forum', 'Introductions');
        since();
        await _create(tester);
        expect(_inRow(_talk), findsOneWidget);
        expect(since(), [1, 1, 1, 1]);
      });
    }

    testWidgets('but not after one is refused', (tester) async {
      final app = _app()
        ..api.failures['startThread'] = const EventFailure(
          FailureKind.refused,
          'Slow down.',
          status: 429,
        );
      final since = _watchForum(app, 'introductions');
      await openHosted(tester, app);
      await _open(tester);
      await pick(tester, 'Forum', 'Introductions');
      since();
      await _create(tester);
      expect(sheet, findsOneWidget);
      expect(since(), [0, 0, 0, 0]);
    });
  });

  group('no thread any more', () {
    final cases = <String, (EventFailure, EventDetail?, String)>{
      'cancelled': (conflict('not_live'), market(isOff: true), _off),
      'over': (conflict('event_over'), _with(null), _over),
      'forbidden': (
        forbidden,
        market(canEdit: false),
        'You can’t manage this event any more.',
      ),
      'lost, and cancelled since': (lost, market(isOff: true), _off),
      'lost, and out of sight': (lost, _with(null), _unseen),
    };
    for (final MapEntry(key: name, value: (error, now, text))
        in cases.entries) {
      testWidgets(name, (tester) async {
        final app = _app()..api.failures['startThread'] = error;
        await openHosted(tester, app);
        app.api.detailResult = now;
        await _send(tester);
        expect(sheet, findsNothing);
        expect(find.text(text), findsOneWidget);
        expect(find.byType(RowBox), findsNothing);
      });
    }

    testWidgets('started in a forum its host cannot see', (tester) async {
      final app = _app()..api.threadResult = _with(null);
      await openHosted(tester, app);
      await _send(tester);
      expect(sheet, findsNothing);
      expect(find.text(_unseen), findsOneWidget);
    });

    testWidgets('the event is gone', (tester) async {
      final app = _app()..api.failures['startThread'] = goneAway;
      await openHosted(tester, app);
      app.api.detailResult = null;
      await _send(tester);
      expect(sheet, findsNothing);
      expect(find.text('Event not found'), findsOneWidget);
    });
  });

  testWidgets('two quick presses start one', (tester) async {
    final app = _app();
    final held = app.api.hold('startThread');
    await openHosted(tester, app);
    await _open(tester);
    await pick(tester, 'Forum', 'Local meetups');
    await tester.tap(inSheet('Create thread'));
    await tester.tap(inSheet('Create thread'));
    await tester.pump();
    expect(inSheet('Creating…'), findsOneWidget);
    expect(_forum(tester).onTap, isNull);
    app.api.threadResult = _with(DiscussionState.open);
    held.complete();
    await settle(tester);
    expect(app.api.callsTo('startThread'), hasLength(1));
    expect(sheet, findsNothing);
  });

  testWidgets('another member closes the sheet, and is told nothing', (
    tester,
  ) async {
    final app = _app();
    final held = app.api.hold('startThread');
    app.api.failures['startThread'] = conflict('not_live');
    await openHosted(tester, app);
    await _open(tester);
    await pick(tester, 'Forum', 'Local meetups');
    await tester.tap(inSheet('Create thread'));
    await tester.pump();
    app.signIn('bea');
    await settle(tester);
    expect(sheet, findsNothing);
    held.complete();
    await settle(tester);
    expect(find.text(_off), findsNothing);
  });

  group('every phone', () {
    for (final phone in testPhones) {
      for (final state in DiscussionState.values) {
        testWidgets('${state.name}, ${phoneName(phone)}', (tester) async {
          await openHosted(tester, _app(state), phone: phone, height: 5000);
          expect(find.byType(RowBox), findsOneWidget);
          expect(tester.takeException(), isNull);
          await expectAccessible(tester);
        });
      }

      testWidgets('the sheet, ${phoneName(phone)}', (tester) async {
        final app = _app()..api.failures['startThread'] = busy('x');
        await openHosted(tester, app, phone: phone, height: 700);
        await _open(tester);
        await _create(tester);
        expect(tester.takeException(), isNull);
        await expectAccessible(tester);
        await pick(tester, 'Forum', 'Local meetups');
        await _create(tester);
        expect(tester.takeException(), isNull);
        await expectAccessible(tester);
      });
    }
  });
}
