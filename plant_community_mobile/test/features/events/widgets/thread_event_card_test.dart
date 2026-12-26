// The event at the top of its forum thread.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/models/thread_event.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/widgets/event_cover.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_buttons.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_card.dart';
import 'package:plant_community_mobile/features/events/widgets/thread_event_card.dart';
import 'package:plant_community_mobile/features/forum/live/live_updates_settings.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';

import '../../forum/support/forum_test_support.dart';
import '../support/event_builders.dart';
import '../support/form_app.dart';
import '../support/phone_matrix.dart';
import '../support/thread_app.dart';

const _slug = 'swap-ab12cd';
const _dec26 = '2026-12-26';
const _jan2 = '2027-01-02';

LiveThreadEvent _market({Reply? myReply, int attending = 18}) => aThreadEvent(
  next: aMarketDay(_dec26, myReply: myReply, attending: attending),
);

EventFailure _refused(String code, String message) =>
    EventFailure(FailureKind.refused, message, status: 409, code: code);

const _gone = EventFailure(FailureKind.gone, 'Gone.', status: 404);

bool _isMuted(WidgetTester tester) =>
    tester.widget<EventCover>(find.byType(EventCover)).muted;

/// A live event has the topic read again.
Future<void> _topicUpdated(WidgetTester tester, FormApp app) async {
  app.live.last.serverEvent('topic.updated');
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

const _offline = EventFailure(
  FailureKind.offline,
  'Check your connection and try again.',
);

/// A thread longer than the screen.
final _longThread = [for (var id = 1; id <= 40; id++) post(id: id)];

Future<void> _scrollTo(WidgetTester tester, double offset) async {
  tester.widget<ListView>(find.byType(ListView)).controller!.jumpTo(offset);
  await settle(tester);
}

void main() {
  setUpAll(loadAppFonts);

  group('the mockups', () {
    testThread('thread', (tester) async {
      await openThread(tester, threadApp(_market()));
      expect(inCard(threadTitle), findsOneWidget);
      expect(inCard('Sat, Dec 26, 9:00 AM to 3:00 PM'), findsOneWidget);
      expect(inCard('Riverside Community Hall, Calgary, AB'), findsOneWidget);
      expect(inCard('Every Saturday until Apr 24, 2027'), findsOneWidget);
      expect(replyShown(tester), isNull);
      expect(inCard('18 attending'), findsOneWidget);
      expect(_isMuted(tester), isFalse);
    });

    testThread('thread-yes', (tester) async {
      final app = threadApp(_market());
      app.api.replyResult = (attendingCount: 19, myReply: Reply.attending);
      await openThread(tester, app);
      final sent = app.api.hold('reply');
      await tester.tap(inCard('Attending'));
      await tester.pump();
      expect(replyShown(tester), Reply.attending);
      expect(
        tester.widget<ReplyButtons>(find.byType(ReplyButtons)).busy,
        isTrue,
      );
      sent.complete();
      await settle(tester);
      expect(replyShown(tester), Reply.attending);
      expect(inCard('19 attending'), findsOneWidget);
      expect(app.api.callsTo('reply').single.args, [
        _slug,
        _dec26,
        Reply.attending,
      ]);
    });

    testThread('thread-out', (tester) async {
      final app = threadApp(_market(), viewer: null);
      await openThread(tester, app);
      expect(inCard('18 attending. Sign in to reply.'), findsOneWidget);
      await press(tester, inCard('Attending'));
      expect(app.at, '/login?from=${Uri.encodeQueryComponent(threadPath)}');
      expect(app.api.callsTo('reply'), isEmpty);
    });

    testThread('thread-plain', (tester) async {
      final app = threadApp(
        aThreadEvent(next: aMarketDay(_dec26), repeatText: ''),
      );
      await openThread(tester, app);
      final plain = tester.getSize(find.byType(EventCover)).height;
      expect(plain, 88);
      expect(
        find.descendant(of: card, matching: find.byIcon(LucideIcons.repeat)),
        findsNothing,
      );
    });

    testThread('thread-off', (tester) async {
      await openThread(
        tester,
        threadApp(
          aThreadEvent(
            status: EventStatus.cancelled,
            last: aMarketDay('2026-12-19'),
          ),
        ),
      );
      expect(inCard(threadTitle), findsOneWidget);
      expect(inCard('This event is cancelled'), findsOneWidget);
      expect(inCard('Riverside Community Hall, Calgary, AB'), findsOneWidget);
      expect(inCard('Every Saturday until Apr 24, 2027'), findsNothing);
      expect(find.byType(ReplyButtons), findsNothing);
      expect(find.textContaining('attending'), findsNothing);
      expect(find.textContaining('last date'), findsNothing);
      expect(inCard('View event'), findsOneWidget);
      expect(_isMuted(tester), isTrue);
    });

    testThread('thread-ended', (tester) async {
      await openThread(
        tester,
        threadApp(aThreadEvent(ended: true, last: aMarketDay('2026-12-19'))),
      );
      expect(inCard('This event is over'), findsOneWidget);
      expect(inCard('The last date was Sat, Dec 19.'), findsOneWidget);
      expect(find.byType(ReplyButtons), findsNothing);
      expect(_isMuted(tester), isTrue);
    });

    testThread('thread-removed', (tester) async {
      await openThread(tester, threadApp(const RemovedThreadEvent()));
      final note = inCard('The event this thread was about was removed.');
      expect(note, findsOneWidget);
      final title = find.byKey(const ValueKey('thread-title'));
      expect(title, findsOneWidget);
      expect(
        tester.getBottomLeft(title).dy,
        lessThan(tester.getTopLeft(note).dy),
      );
      expect(find.text('View event'), findsNothing);
    });
  });

  group('a screen reader comes to', () {
    const removed = 'The event this thread was about was removed.';
    const place = 'Riverside Community Hall, Calgary, AB';
    for (final (name, event, viewer, inOrder) in [
      (
        'live',
        _market() as ThreadEvent,
        'amy' as String?,
        [
          [threadTitle],
          ['Sat, Dec 26, 9:00 AM', place, 'Every Saturday'],
          ['18 attending'],
          ['Attending'],
          ['Not attending'],
          ['View event'],
        ],
      ),
      (
        'signed out',
        _market(),
        null,
        [
          [threadTitle],
          ['Sat, Dec 26, 9:00 AM', place, 'Every Saturday'],
          ['18 attending. Sign in to reply.'],
          ['Attending'],
          ['Not attending'],
          ['View event'],
        ],
      ),
      (
        'cancelled',
        aThreadEvent(status: EventStatus.cancelled),
        'amy',
        [
          [threadTitle],
          [place, 'This event is cancelled'],
          ['View event'],
        ],
      ),
      (
        'ended',
        aThreadEvent(ended: true, last: aMarketDay('2026-12-19')),
        'amy',
        [
          [threadTitle],
          [place, 'This event is over', 'The last date was Sat, Dec 19.'],
          ['View event'],
        ],
      ),
      (
        'removed',
        const RemovedThreadEvent(),
        'amy',
        [
          [threadTitle],
          [removed],
        ],
      ),
    ]) {
      testThread('a $name event in order, then to the first post', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await openThread(
          tester,
          threadApp(
            event,
            viewer: viewer,
            posts: [
              post(id: 1, body: const [ParagraphBlock('Bring your cuttings')]),
            ],
          ),
        );
        final labels = [
          for (final node in tester.semantics.simulatedAccessibilityTraversal())
            if (node.label.isNotEmpty) node.label,
        ];
        // The top bar has the title too.
        final start = labels.lastIndexOf(threadTitle);
        expect(start, isNonNegative, reason: '$labels');
        final read = labels.sublist(start);
        for (final (i, words) in inOrder.indexed) {
          for (final one in words) {
            expect(read[i], contains(one), reason: '$labels');
          }
        }
        final first = labels.indexWhere((l) => l.contains('Bring your'));
        expect(first, start + inOrder.length, reason: '$labels');
        for (final one in [threadTitle, 'attending', 'event', place]) {
          expect(labels[first], isNot(contains(one)));
        }
        handle.dispose();
      });
    }
  });

  testThread('over, with one date or none that was on', (tester) async {
    await openThread(
      tester,
      threadApp(
        aThreadEvent(
          ended: true,
          repeatText: '',
          last: aMarketDay('2026-12-19'),
        ),
      ),
    );
    expect(inCard('It was on Sat, Dec 19.'), findsOneWidget);
  });

  testThread('no date on right now', (tester) async {
    await openThread(tester, threadApp(aThreadEvent()));
    expect(inCard('No dates are on right now'), findsOneWidget);
    expect(find.byType(ReplyButtons), findsNothing);
  });

  testThread('online', (tester) async {
    await openThread(
      tester,
      threadApp(aThreadEvent(next: aMarketDay(_dec26), online: true)),
    );
    expect(inCard('Online'), findsOneWidget);
  });

  testThread('it is the heading', (tester) async {
    final handle = tester.ensureSemantics();
    await openThread(tester, threadApp(_market()));
    expect(
      tester.getSemantics(inCard(threadTitle)),
      isSemantics(label: threadTitle, isHeader: true),
    );
    handle.dispose();
  });

  testThread('View event opens its page', (tester) async {
    final app = threadApp(_market());
    app.api.detailResult = aMockEvent(upcoming: [aMarketDay(_dec26)]);
    await openThread(tester, app);
    await press(tester, inCard('View event'));
    expect(Uri.parse(app.at).path, eventPath(_slug));
  });

  testThread('a_live_update_does_not_undo_a_reply', (tester) async {
    final app = threadApp(_market());
    app.api.replyResult = (attendingCount: 19, myReply: Reply.attending);
    await openThread(tester, app);
    final reads = app.forum.peekCalls;
    app.forum.peekGate = Completer<void>();
    await _topicUpdated(tester, app);
    expect(app.forum.peekCalls, reads + 1);

    await press(tester, inCard('Attending'));
    expect(inCard('19 attending'), findsOneWidget);
    // Asked for before the reply, answered after it.
    app.forum.peekGate!.complete();
    await settle(tester);
    expect(replyShown(tester), Reply.attending);
    expect(inCard('19 attending'), findsOneWidget);
  });

  testThread('catching up on opening does not undo a reply', (tester) async {
    final app = threadApp(_market());
    app.api.replyResult = (attendingCount: 19, myReply: Reply.attending);
    app.forum.peekGate = Completer<void>();
    await openThread(tester, app);
    expect(app.forum.peekCalls, 1);
    await press(tester, inCard('Attending'));
    app.forum.peekGate!.complete();
    await settle(tester);
    expect(replyShown(tester), Reply.attending);
    expect(inCard('19 attending'), findsOneWidget);
  });

  testThread('a live update shows what others changed', (tester) async {
    final app = threadApp(_market());
    await openThread(tester, app);
    app.forum.topicDetail = topicDetail(
      title: threadTitle,
      event: _market(attending: 25),
    );
    await _topicUpdated(tester, app);
    expect(inCard('25 attending'), findsOneWidget);
  });

  testThread('pulling to refresh does not undo a reply', (tester) async {
    final app = threadApp(_market());
    app.api.replyResult = (attendingCount: 19, myReply: Reply.attending);
    await openThread(tester, app);
    app.forum.peekGate = Completer<void>();
    unawaited(
      tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show(),
    );
    await settle(tester);
    await tester.tap(inCard('Attending'));
    await settle(tester);
    app.forum.peekGate!.complete();
    await settle(tester);
    expect(inCard('19 attending'), findsOneWidget);
  });

  testThread('a_reply_here_shows_on_the_event_page', (tester) async {
    final app = threadApp(_market());
    app.api
      ..detailResult = aMockEvent(
        upcoming: [aMarketDay(_dec26), aMarketDay(_jan2)],
      )
      ..replyResult = (attendingCount: 19, myReply: Reply.attending);
    await openThread(tester, app);
    // The page is opened first: it must hear of the reply, or read it anew.
    unawaited(app.router.push(eventPath(_slug)));
    await settle(tester);
    unawaited(app.router.push(threadPath));
    await settle(tester);
    await press(tester, inCard('Attending').last);
    app.router.pop();
    await settle(tester);
    final page = tester.widget<ReplyCard>(find.byType(ReplyCard));
    expect(page.row.myReply, Reply.attending);
    expect(page.row.attendingCount, 19);
  });

  testThread('a reply on the event page shows here', (tester) async {
    final app = threadApp(_market());
    app.api
      ..detailResult = aMockEvent(upcoming: [aMarketDay(_dec26)])
      ..replyResult = (attendingCount: 17, myReply: Reply.notAttending);
    await openThread(tester, app);
    await press(tester, inCard('View event'));
    await press(tester, find.text('Not attending'));
    // Back in the thread it is read again: what shows must not wait for that.
    app.forum.peekGate = Completer<void>();
    app.router.pop();
    await settle(tester);
    expect(replyShown(tester), Reply.notAttending);
    expect(inCard('17 attending'), findsOneWidget);
  });

  testThread('a host blocked on their page takes it away', (tester) async {
    final app = threadApp(_market());
    // On, the thread is read again on return, whatever happened.
    FlutterSecureStorage.setMockInitialValues({liveUpdatesKey: 'off'});
    await openThread(tester, app);
    expect(card, findsOneWidget);
    unawaited(app.router.push('/forum/users/alice'));
    await settle(tester);
    app.forum.topicDetail = topicDetail(title: threadTitle, isBlocked: true);
    app.container
        .read(authorBlockChangesProvider.notifier)
        .emit(username: 'alice', blocked: true);
    app.router.pop();
    await settle(tester);
    expect(find.text(threadTitle), findsWidgets);
    expect(card, findsNothing);
  });

  group('refused', () {
    testThread('and it can be tried again', (tester) async {
      final app = threadApp(_market());
      app.api.failures['reply'] = const EventFailure(
        FailureKind.offline,
        'Check your connection and try again.',
      );
      await openThread(tester, app);
      const text =
          'Your reply was not saved. Check your connection and try again.';
      final said = await spokenDuring(
        tester,
        () => press(tester, inCard('Attending')),
      );
      expect(said, [text]);
      expect(inCard(text), findsOneWidget);
      expect(replyShown(tester), isNull);

      app.api.failures.clear();
      await press(tester, inCard('Attending'));
      expect(inCard(text), findsNothing);
    });

    testThread('cancelled_while_reading_turns_the_card', (tester) async {
      final app = threadApp(_market());
      app.api
        ..failures['reply'] = _refused('not_live', 'This event is cancelled.')
        ..detailResult = aMockEvent(status: EventStatus.cancelled);
      await openThread(tester, app);
      final said = await spokenDuring(
        tester,
        () => press(tester, inCard('Attending')),
      );
      expect(inCard('This event is cancelled'), findsOneWidget);
      expect(find.byType(ReplyButtons), findsNothing);
      expect(said, ['This event is cancelled.']);
    });

    for (final (code, text) in [
      ('date_cancelled', 'This date is cancelled.'),
      ('date_over', 'This date is over.'),
    ]) {
      testThread('$code: the card moves on to the next date', (tester) async {
        final app = threadApp(_market());
        app.api
          ..failures['reply'] = _refused(code, text)
          ..detailResult = aMockEvent(upcoming: [aMarketDay(_jan2)]);
        await openThread(tester, app);
        final reads = app.forum.peekCalls;
        app.forum.topicDetail = topicDetail(
          title: threadTitle,
          event: aThreadEvent(next: aMarketDay(_jan2, attending: 4)),
        );
        final said = await spokenDuring(
          tester,
          () => press(tester, inCard('Attending')),
        );
        expect(inCard('Sat, Jan 2, 2027, 9:00 AM to 3:00 PM'), findsOneWidget);
        expect(inCard('4 attending'), findsOneWidget);
        expect(replyShown(tester), isNull);
        expect(inCard('Saturday, December 26: $text'), findsOneWidget);
        expect(said, [
          text,
          'Next date: Saturday, January 2, 2027, 9:00 AM to 3:00 PM',
        ]);
        expect(app.forum.peekCalls, reads + 1);
      });
    }

    testThread('date_over, and the event cancelled too: both are said', (
      tester,
    ) async {
      final app = threadApp(_market());
      app.api.failures['reply'] = _refused('date_over', 'This date is over.');
      await openThread(tester, app);
      app.forum.topicDetail = topicDetail(
        title: threadTitle,
        event: aThreadEvent(status: EventStatus.cancelled),
      );
      final said = await spokenDuring(
        tester,
        () => press(tester, inCard('Attending')),
      );
      expect(said, ['This date is over.', 'This event is cancelled']);
    });

    testThread('after scrolling on: said, and there on scrolling back', (
      tester,
    ) async {
      final app = threadApp(_market(), posts: _longThread);
      await openThread(tester, app, height: 852);
      final sent = app.api.hold('reply');
      app.api.failures['reply'] = _offline;
      await tester.tap(inCard('Attending'));
      await _scrollTo(tester, 4000);
      expect(card, findsNothing);

      const text =
          'Your reply was not saved. Check your connection and try again.';
      final said = await spokenDuring(tester, () async {
        sent.complete();
        await settle(tester);
      });
      expect(said, [text]);
      await _scrollTo(tester, 4500);
      await _scrollTo(tester, 0);
      expect(inCard(text), findsOneWidget);
      expect(replyShown(tester), isNull);
    });

    testThread('after scrolling on, the date being over: it is read again', (
      tester,
    ) async {
      final app = threadApp(_market(), posts: _longThread);
      await openThread(tester, app, height: 852);
      final reads = app.forum.peekCalls;
      final sent = app.api.hold('reply');
      app.api.failures['reply'] = _refused('date_over', 'This date is over.');
      app.forum.topicDetail = topicDetail(
        title: threadTitle,
        event: aThreadEvent(next: aMarketDay(_jan2, attending: 4)),
      );
      await tester.tap(inCard('Attending'));
      await _scrollTo(tester, 4000);
      expect(card, findsNothing);

      final said = await spokenDuring(tester, () async {
        sent.complete();
        await settle(tester);
      });
      expect(app.forum.peekCalls, reads + 1);
      expect(said, [
        'This date is over.',
        'Next date: Saturday, January 2, 2027, 9:00 AM to 3:00 PM',
      ]);
      await _scrollTo(tester, 0);
      expect(inCard('4 attending'), findsOneWidget);
      expect(
        inCard('Saturday, December 26: This date is over.'),
        findsOneWidget,
      );
    });

    testThread('a card with nothing left to say is let go', (tester) async {
      final app = threadApp(_market(), posts: _longThread);
      await openThread(tester, app, height: 852);
      final sent = app.api.hold('reply');
      await tester.tap(inCard('Attending'));
      await _scrollTo(tester, 4000);
      expect(find.byType(ThreadEventCard, skipOffstage: false), findsOneWidget);
      sent.complete();
      await settle(tester);
      expect(find.byType(ThreadEventCard, skipOffstage: false), findsNothing);
    });

    testThread('here: the event page under it does not say it again', (
      tester,
    ) async {
      final app = threadApp(_market());
      app.api
        ..detailResult = aMockEvent(upcoming: [aMarketDay(_dec26)])
        ..failures['reply'] = _offline;
      await openThread(tester, app);
      unawaited(app.router.push(eventPath(_slug)));
      await settle(tester);
      unawaited(app.router.push(threadPath));
      await settle(tester);
      final here = await spokenDuring(
        tester,
        () => press(tester, inCard('Attending').last),
      );
      expect(here, hasLength(1));

      app.router.pop();
      final said = await spokenDuring(tester, () => settle(tester));
      expect(find.byType(ReplyCard), findsOneWidget);
      expect(said, isEmpty);
      expect(find.textContaining('was not saved'), findsNothing);
    });

    testThread('a date that is gone', (tester) async {
      final app = threadApp(_market());
      app.api
        ..failures['reply'] = _gone
        ..detailResult = aMockEvent(upcoming: [aMarketDay(_jan2)]);
      await openThread(tester, app);
      app.forum.topicDetail = topicDetail(
        title: threadTitle,
        event: aThreadEvent(next: aMarketDay(_jan2)),
      );
      await press(tester, inCard('Attending'));
      expect(inCard('Sat, Jan 2, 2027, 9:00 AM to 3:00 PM'), findsOneWidget);
      expect(inCard('The date you replied to was taken off.'), findsOneWidget);
    });

    testThread('a removed event leaves the title and a note', (tester) async {
      final app = threadApp(_market());
      app.api
        ..failures['reply'] = _gone
        ..detailResult = null;
      await openThread(tester, app);
      app.forum.topicDetail = topicDetail(
        title: threadTitle,
        event: const RemovedThreadEvent(),
      );
      final said = await spokenDuring(
        tester,
        () => press(tester, inCard('Attending')),
      );
      expect(
        inCard('The event this thread was about was removed.'),
        findsOneWidget,
      );
      expect(said.last, 'The event this thread was about was removed.');
    });

    testThread('on the event page, about another date: not said here', (
      tester,
    ) async {
      final app = threadApp(_market());
      app.api.detailResult = aMockEvent(
        upcoming: [aMarketDay(_dec26), aMarketDay(_jan2)],
      );
      await openThread(tester, app);
      unawaited(app.router.push(eventPath(_slug, date: _jan2)));
      await settle(tester);
      app.api.failures['reply'] = const EventFailure(
        FailureKind.offline,
        'Check your connection and try again.',
      );
      await press(tester, find.text('Attending'));
      expect(find.textContaining('was not saved'), findsOneWidget);
      app.router.pop();
      final said = await spokenDuring(tester, () => settle(tester));
      expect(find.textContaining('was not saved'), findsNothing);
      expect(said, isEmpty);
    });
  });

  group('fits', () {
    final events = <String, ThreadEvent>{
      'a date to reply to': _market(myReply: Reply.notAttending),
      'cancelled': aThreadEvent(status: EventStatus.cancelled),
      'over': aThreadEvent(ended: true, last: aMarketDay('2026-12-19')),
      'removed': const RemovedThreadEvent(),
    };
    for (final phone in testPhones) {
      for (final MapEntry(key: name, value: event) in events.entries) {
        testThread('$name, ${phoneName(phone)}', (tester) async {
          // Without posts: their own links are smaller than a fingertip.
          final app = threadApp(event, posts: const []);
          await openThread(tester, app, phone: phone);
          expect(tester.takeException(), isNull);
          expect(tester.getSize(card).height, greaterThan(48));
          await expectAccessible(tester);
        });
      }
    }

    for (final (viewer, count) in [
      ('amy', '18 attending'),
      (null, '18 attending. Sign in to reply.'),
    ]) {
      final who = viewer == null ? 'signed out' : 'signed in';
      testThread('fits_at_320_and_200_percent, $who', (tester) async {
        final app = threadApp(_market(), viewer: viewer);
        await openThread(tester, app, phone: smallLargeText);
        expect(tester.takeException(), isNull);
        expect(
          tester.getTopLeft(inCard('View event')).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(inCard(count)).dy),
        );
      });
    }

    testThread('the count is beside the link at normal size', (tester) async {
      await openThread(tester, threadApp(_market()));
      expect(
        tester.getCenter(inCard('View event')).dy,
        moreOrLessEquals(
          tester.getCenter(inCard('18 attending')).dy,
          epsilon: 2,
        ),
      );
    });
  });
}
