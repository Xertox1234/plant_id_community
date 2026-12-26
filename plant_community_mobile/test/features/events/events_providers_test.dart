import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/event_rows.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';

import 'support/event_builders.dart';
import 'support/fake_events_api.dart';

class _Viewer extends Notifier<String?> {
  @override
  String? build() => 'amy';

  void set(String? viewer) => state = viewer;
}

final _viewer = NotifierProvider<_Viewer, String?>(_Viewer.new);

const _offline = EventFailure(FailureKind.offline, 'Check your connection.');
const _gone = EventFailure(FailureKind.gone, 'Gone.', status: 404);
const _all = EventFilters();

EventFailure _refused(String code) => EventFailure(
  FailureKind.refused,
  'Refused: $code.',
  status: 409,
  code: code,
);

/// An app with [api] behind it and `amy` signed in.
class _App {
  _App() {
    addTearDown(container.dispose);
  }

  final api = FakeEventsApi();
  late final container = ProviderContainer(
    overrides: [
      eventsApiProvider.overrideWithValue(api),
      forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
    ],
  );

  EventChanges get changes => container.read(eventChangesProvider.notifier);
  void signIn(String? viewer) => container.read(_viewer.notifier).set(viewer);
  void block() => container
      .read(authorBlockChangesProvider.notifier)
      .emit(username: 'pothos_pete', blocked: true);
  void mute() => container
      .read(authorMuteChangesProvider.notifier)
      .emit(username: 'pothos_pete', muted: true);

  // Each keeps its provider alive, as a mounted screen does.
  Future<EventsList> openList({
    EventFilters filters = _all,
    String? viewer = 'amy',
  }) async {
    final provider = eventsListProvider(filters, viewer);
    container.listen(provider, (_, _) {});
    await pumpEventQueue();
    return container.read(provider.notifier);
  }

  PagedList<DateCard> list({
    EventFilters filters = _all,
    String? viewer = 'amy',
  }) => container.read(eventsListProvider(filters, viewer)).requireValue;

  List<String> get ids => [for (final row in list().items) row.uuid];

  Future<EventDetailNotifier> openEvent({String? viewer = 'amy'}) async {
    final provider = eventDetailProvider('swap', viewer);
    container.listen(provider, (_, _) {});
    await pumpEventQueue();
    return container.read(provider.notifier);
  }

  AsyncValue<EventDetail> get page =>
      container.read(eventDetailProvider('swap', 'amy'));
  EventDateRow? date(String uuid) => findDate(page.requireValue, uuid);

  EventReplies openReplies({String? viewer = 'amy'}) {
    final provider = eventRepliesProvider('swap', viewer);
    container.listen(provider, (_, _) {});
    return container.read(provider.notifier);
  }

  EventRepliesState get replies =>
      container.read(eventRepliesProvider('swap', 'amy'));
}

DateChanged _attending(String date, {int count = 5}) => DateChanged(
  slug: 'swap',
  date: date,
  attendingCount: count,
  myReply: Reply.attending,
  replyKnown: true,
);

Future<EventFailure?> _failureOf(Future<void> work) async {
  try {
    await work;
    return null;
  } on EventFailure catch (e) {
    return e;
  }
}

void main() {
  group('changes', () {
    test('a read is given only what came after its mark', () {
      final app = _App();
      app.changes.add(_attending('d1'));
      final mark = app.changes.mark();
      expect(app.changes.since(mark), isEmpty);
      app.changes.add(_attending('d2'));
      expect(
        [for (final c in app.changes.since(mark)) (c as DateChanged).date],
        ['d2'],
      );
    });

    test('an entry goes once a newer one says all it said', () {
      final app = _App();
      final mark = app.changes.mark();
      app.changes.add(
        const DateChanged(slug: 'swap', date: 'd1', cancelled: true),
      );
      for (var i = 0; i < 100; i++) {
        app.changes.add(_attending('d1', count: i));
      }
      final left = app.changes.since(mark).cast<DateChanged>().toList();
      // The oldest mark there is still learns both facts.
      expect(left, hasLength(2));
      expect(left.first.cancelled, isTrue);
      expect(left.last.attendingCount, 99);

      app.changes.add(const EventRemoved('swap'));
      expect(app.changes.since(mark), hasLength(1));
    });

    test('a new viewer starts with none, and an old mark finds none', () {
      final app = _App();
      final mark = app.changes.mark();
      app.changes.add(_attending('d1'));
      app.signIn('ben');
      expect(app.changes.since(mark), isEmpty);
      app.changes.add(_attending('d2'));
      expect(app.changes.since(mark), isEmpty);
    });
  });

  group('retry', () {
    test('only a failed connection or server is asked again', () {
      for (final kind in FailureKind.values) {
        expect(
          eventsRetry(0, EventFailure(kind, '')) != null,
          kind == FailureKind.offline || kind == FailureKind.server,
          reason: kind.name,
        );
      }
    });

    testWidgets('a_4xx_is_not_retried', (tester) async {
      final app = _App();
      app.api.failures['list'] = _refused('bad_filter');
      app.api.failures['options'] = _offline;
      app.container.listen(eventsListProvider(_all, 'amy'), (_, _) {});
      app.container.listen(eventOptionsProvider('amy'), (_, _) {});
      app.container.listen(eventDetailProvider('swap', 'amy'), (_, _) {});
      app.container.listen(
        eventAttendeesProvider('swap', 'd1', 'amy'),
        (_, _) {},
      );
      app.api.failures['attendees'] = _refused('no');
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(app.api.callsTo('list'), hasLength(1));
      expect(app.api.callsTo('detail'), hasLength(1));
      expect(app.api.callsTo('attendees'), hasLength(1));
      expect(app.api.callsTo('options').length, greaterThan(1));
      expect(app.page.error, isA<EventFailure>());
      app.container.dispose();
    });
  });

  group('list', () {
    test('a_reply_on_the_page_shows_on_the_list', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1), aCard(2)])
        ..detailResult = anEvent(upcoming: [aDate(1), aDate(2)])
        ..replyResult = (attendingCount: 5, myReply: Reply.attending);
      await app.openList();
      await app.openEvent();
      await app.openReplies().send(app.date('d1')!, Reply.attending);

      for (final row in [app.list().items.first, app.date('d1')!]) {
        expect(row.myReply, Reply.attending);
        expect(row.attendingCount, 5);
      }
      expect(app.list().items.last.myReply, isNull);
      expect(app.api.callsTo('list'), hasLength(1));
    });

    test('an older first page does not undo a reply', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)]);
      final gate = app.api.hold('list');
      await app.openList();
      app.changes.add(_attending('d1'));
      gate.complete();
      await pumpEventQueue();
      expect(app.list().items.single.myReply, Reply.attending);
    });

    test('a_removed_event_leaves_the_list', () async {
      final app = _App();
      app.api.listResult = CursorPage(
        items: [
          aCard(1),
          aCard(2, slug: 'sale'),
          aCard(3),
        ],
        next: 'p2',
      );
      await app.openList();
      app.changes.add(const EventRemoved('swap'));
      expect(app.ids, ['d2']);
      expect(app.list().nextUrl, 'p2');
    });

    test('a row removed while a page loads stays away', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1), aCard(2)], next: 'p2')
        // Pages can overlap: d1 comes round again.
        ..pages['p2'] = CursorPage(
          items: [
            aCard(1),
            aCard(2),
            aCard(3, slug: 'sale'),
            aCard(4),
          ],
          next: 'p3',
        )
        ..pages['p3'] = CursorPage(items: [aCard(5, slug: 'sale')]);
      final list = await app.openList();
      final gate = app.api.hold('nextPage');
      final more = list.loadMore();
      app.changes.add(const DateRemoved(slug: 'swap', date: 'd1'));
      app.changes.add(const DateRemoved(slug: 'swap', date: 'd4'));
      gate.complete();
      await more;
      expect(app.ids, ['d2', 'd3']);
      await list.loadMore();
      expect(app.ids, ['d2', 'd3', 'd5']);
      expect(
        [for (final call in app.api.callsTo('nextPage')) call.args.single],
        ['p2', 'p3'],
      );
    });

    test('a reply shows on a row the next page was bringing', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1)], next: 'p2')
        ..pages['p2'] = CursorPage(items: [aCard(2)]);
      final list = await app.openList();
      final gate = app.api.hold('nextPage');
      final more = list.loadMore();
      app.changes.add(_attending('d2'));
      app.changes.add(_attending('d1'));
      gate.complete();
      await more;
      expect(
        [for (final row in app.list().items) row.myReply],
        [Reply.attending, Reply.attending],
      );
    });

    test('a_failed_next_page_keeps_the_rows_and_can_be_retried', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1)], next: 'p2')
        ..pages['p2'] = CursorPage(items: [aCard(2)])
        ..failures['nextPage'] = _offline;
      final list = await app.openList();
      expect(await _failureOf(list.loadMore()), _offline);
      expect(app.ids, ['d1']);
      expect(app.list().isLoadingMore, isFalse);

      app.api.failures.clear();
      await list.loadMore();
      expect(app.ids, ['d1', 'd2']);
      expect(app.list().hasMore, isFalse);
    });

    test('a next page is asked for once at a time', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1)], next: 'p2')
        ..pages['p2'] = CursorPage(items: [aCard(2)]);
      final list = await app.openList();
      await Future.wait([list.loadMore(), list.loadMore()]);
      expect(app.api.callsTo('nextPage'), hasLength(1));
      expect(app.ids, ['d1', 'd2']);
    });

    test('a cursor no longer accepted starts again from the first', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)], next: 'old');
      final list = await app.openList();
      app.api
        ..listResult = CursorPage(items: [aCard(1)], next: 'new')
        ..pages['new'] = CursorPage(items: [aCard(2)])
        ..failures['nextPage'] = const EventFailure(
          FailureKind.refused,
          'Invalid cursor',
          status: 404,
        );
      final gate = app.api.hold('list');
      final more = list.loadMore();
      await pumpEventQueue();
      app.api.failures.clear();
      gate.complete();
      await more;
      expect(app.ids, ['d1', 'd2']);
    });

    test('an edited event reloads the list, as long as it was', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1)], next: 'p2')
        ..pages['p2'] = CursorPage(items: [aCard(2)], next: 'p3');
      final list = await app.openList();
      await list.loadMore();
      // d1 has moved behind d2.
      app.api
        ..listResult = CursorPage(items: [aCard(2)], next: 'q2')
        ..pages['q2'] = CursorPage(items: [aCard(3)], next: 'q3');
      app.changes.add(EventReplaced(anEvent()));
      expect(app.ids, ['d1', 'd2'], reason: 'kept until the answer');
      await pumpEventQueue();
      expect(app.ids, ['d2', 'd3']);
      expect(app.list().nextUrl, 'q3');
    });

    test('a page of the old list never joins the new one', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1)], next: 'p2')
        ..pages['p2'] = CursorPage(items: [aCard(9)]);
      final list = await app.openList();
      final gate = app.api.hold('nextPage');
      final more = list.loadMore();
      final fresh = app.api.hold('list');
      app.changes.add(EventReplaced(anEvent()));
      gate.complete();
      await pumpEventQueue();
      expect(app.ids, ['d1']);
      app.api
        ..listResult = CursorPage(items: [aCard(2)], next: 'q2')
        ..pages['q2'] = CursorPage(items: [aCard(3)], next: 'q3');
      fresh.complete();
      await more;
      // The page asked for comes with the new list.
      expect(app.ids, ['d2', 'd3']);
      expect(app.list().isLoadingMore, isFalse);
    });

    test('a list read before an edit is read again', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)]);
      final gate = app.api.hold('list');
      await app.openList();
      app.changes.add(EventReplaced(anEvent()));
      gate.complete();
      await pumpEventQueue();
      expect(app.api.callsTo('list'), hasLength(2));
    });

    test('a failed reload keeps the rows, and more makes up for it', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)], next: 'p2');
      final list = await app.openList();
      app.api.failures['list'] = _offline;
      app.changes.add(EventReplaced(anEvent()));
      await pumpEventQueue();
      expect(app.ids, ['d1']);
      expect(await _failureOf(list.refresh()), _offline);
      expect(app.ids, ['d1']);

      app.api.failures.clear();
      app.api
        ..listResult = CursorPage(items: [aCard(2)], next: 'q2')
        ..pages['q2'] = CursorPage(items: [aCard(3)]);
      await list.loadMore();
      expect(app.ids, ['d2', 'd3']);
    });

    test('a list with no more to load catches up after a failure', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)]);
      final list = await app.openList();
      await list.catchUp();
      expect(app.api.callsTo('list'), hasLength(1), reason: 'up to date');

      app.api.failures['list'] = _offline;
      app.changes.add(EventReplaced(anEvent()));
      await pumpEventQueue();
      expect(await _failureOf(list.catchUp()), _offline);
      expect(app.ids, ['d1']);

      app.api
        ..failures.clear()
        ..listResult = CursorPage(items: [aCard(2)]);
      await list.catchUp();
      expect(app.ids, ['d2']);
      await list.catchUp();
      expect(app.api.callsTo('list'), hasLength(4));
    });

    test('an edit shows on its rows before the list is read again', () async {
      final app = _App();
      app.api.listResult = CursorPage(
        items: [
          aCard(1),
          aCard(2),
          aCard(90),
          aCard(3, slug: 'sale'),
        ],
      );
      await app.openList();
      app.api.failures['list'] = _offline;
      List<bool> cancelled() => [
        for (final row in app.list().items) row.cancelled,
      ];
      app.changes.add(
        EventReplaced(
          anEvent(
            status: EventStatus.cancelled,
            upcoming: [aDate(1, cancelled: true), aDate(2, cancelled: true)],
          ),
        ),
      );
      // Cancelling takes the dates the event does not list too.
      expect(cancelled(), [true, true, true, false]);
      expect(app.list().items.first.event.status, EventStatus.cancelled);

      app.changes.add(
        EventReplaced(anEvent(upcoming: [aDate(1), aDate(2, cancelled: true)])),
      );
      expect(cancelled(), [false, true, true, false]);
      expect(app.list().items.first.event.status, EventStatus.live);
      await pumpEventQueue();
      expect(cancelled(), [false, true, true, false]);
    });

    for (final first in ['reread', 'page']) {
      test(
        'more fails with the reread that overtakes it: $first ends first',
        () async {
          final app = _App();
          app.api
            ..listResult = CursorPage(items: [aCard(1)], next: 'p2')
            ..pages['p2'] = CursorPage(items: [aCard(2)]);
          final list = await app.openList();
          final page = app.api.hold('nextPage');
          final more = _failureOf(list.loadMore());
          final reread = app.api.hold('list');
          app.api.failures['list'] = _offline;
          app.changes.add(EventReplaced(anEvent()));
          for (final gate
              in first == 'page' ? [page, reread] : [reread, page]) {
            gate.complete();
            await pumpEventQueue();
          }
          expect(await more, _offline);
          expect(app.ids, ['d1']);
          expect(app.list().isLoadingMore, isFalse);
        },
      );
    }

    test('a refresh caught by a sign-out ends', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1)])
        ..detailResult = anEvent(upcoming: [aDate(1)]);
      final list = await app.openList();
      final event = await app.openEvent();
      final gates = [app.api.hold('list'), app.api.hold('detail')];
      final caught = [list.refresh(), event.refresh(null), event.load('d90')];
      app.signIn(null);
      await pumpEventQueue();
      final late = [list.refresh(), event.refresh(null), event.load('d91')];
      for (final gate in gates) {
        gate.complete();
      }
      await Future.wait([
        ...caught,
        ...late,
      ]).timeout(const Duration(seconds: 1));
    });

    test('a refresh asked for during another reads after it', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)]);
      final list = await app.openList();
      final gate = app.api.hold('list');
      final both = Future.wait([list.refresh(), list.refresh()]);
      gate.complete();
      await both;
      expect(app.api.callsTo('list'), hasLength(3));
    });

    test('a list that failed is asked for again by refresh', () async {
      final app = _App();
      app.api.failures['list'] = _refused('no');
      final list = await app.openList();
      app.api
        ..failures.clear()
        ..listResult = CursorPage(items: [aCard(1)]);
      await list.refresh();
      expect(app.ids, ['d1']);
    });

    test('a withdrawn reply stays under Attending until a refresh', () async {
      const mine = EventFilters(mine: MineFilter.attending);
      final app = _App();
      app.api.listResult = CursorPage(
        items: [aCard(1, myReply: Reply.attending)],
      );
      final list = await app.openList(filters: mine);
      app.changes.add(
        const DateChanged(
          slug: 'swap',
          date: 'd1',
          attendingCount: 0,
          replyKnown: true,
        ),
      );
      expect(app.list(filters: mine).items.single.myReply, isNull);
      app.api.listResult = const CursorPage(items: []);
      await list.refresh();
      expect(app.list(filters: mine).items, isEmpty);
    });

    group('a reply Attending to a date not listed under Attending', () {
      const mine = EventFilters(mine: MineFilter.attending);

      Future<EventsList> open(_App app, {EventFilters filters = mine}) {
        app.api.listResult = CursorPage(
          items: [aCard(1, myReply: Reply.attending)],
        );
        return app.openList(filters: filters);
      }

      void answerBoth(_App app) => app.api.listResult = CursorPage(
        items: [
          aCard(1, myReply: Reply.attending),
          aCard(2, myReply: Reply.attending),
        ],
      );

      test('is there once the list catches up', () async {
        final app = _App();
        final list = await open(app);
        answerBoth(app);
        app.changes.add(_attending('d2'));
        await pumpEventQueue();
        expect(app.api.callsTo('list'), hasLength(1), reason: 'not at once');

        await list.catchUp();
        await list.catchUp();
        expect(
          [for (final row in app.list(filters: mine).items) row.uuid],
          ['d1', 'd2'],
        );
        expect(app.api.callsTo('list'), hasLength(2));
      });

      test('also when it comes while the list is being read', () async {
        final app = _App();
        final list = await open(app);
        final gate = app.api.hold('list');
        final reading = list.refresh();
        await pumpEventQueue();
        app.changes.add(_attending('d2'));
        gate.complete();
        await reading;

        answerBoth(app);
        await list.catchUp();
        expect(app.list(filters: mine).items, hasLength(2));
      });

      test('but nothing else needs that', () async {
        for (final (filters, change) in [
          (mine, _attending('d1')),
          (_all, _attending('d2')),
          (const EventFilters(mine: MineFilter.hosting), _attending('d2')),
          (
            mine,
            const DateChanged(
              slug: 'swap',
              date: 'd2',
              myReply: Reply.notAttending,
              replyKnown: true,
            ),
          ),
          (
            mine,
            const DateChanged(slug: 'swap', date: 'd2', attendingCount: 3),
          ),
        ]) {
          final app = _App();
          final list = await open(app, filters: filters);
          app.changes.add(change);
          await list.catchUp();
          expect(app.api.callsTo('list'), hasLength(1));
        }
      });
    });

    group('a block', () {
      test('has the list read again once it catches up', () async {
        final app = _App();
        app.api.listResult = CursorPage(items: [aCard(1)]);
        final list = await app.openList();
        app.api.listResult = const CursorPage(items: []);
        app.block();
        await pumpEventQueue();
        expect(app.api.callsTo('list'), hasLength(1));
        await list.catchUp();
        expect(app.ids, isEmpty);
        await list.catchUp();
        expect(app.api.callsTo('list'), hasLength(2));
      });

      test('made while the list is being read has it read again', () async {
        for (final isFirst in [true, false]) {
          final app = _App();
          app.api.listResult = CursorPage(items: [aCard(1)]);
          var hold = app.api.hold('list');
          final list = await app.openList();
          if (!isFirst) {
            hold.complete();
            await pumpEventQueue();
            hold = app.api.hold('list');
            unawaited(list.refresh());
            await pumpEventQueue();
          }
          final before = app.api.callsTo('list').length;
          app.block();
          hold.complete();
          await pumpEventQueue();
          expect(app.api.callsTo('list'), hasLength(before + 1));
        }
      });

      test('is not a mute, which asks nothing', () async {
        final app = _App();
        final list = await app.openList();
        app.mute();
        await list.catchUp();
        expect(app.api.callsTo('list'), hasLength(1));
      });
    });

    testWidgets('a change made while the list is hidden is there on return', (
      tester,
    ) async {
      final app = _App();
      app.api.listResult = CursorPage(
        items: [
          aCard(1),
          aCard(2),
          aCard(3, slug: 'sale'),
        ],
      );
      final shown = ValueNotifier(true);
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: app.container,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: ValueListenableBuilder(
              valueListenable: shown,
              // What the tabs do to one that is not in front.
              builder: (_, on, child) => TickerMode(enabled: on, child: child!),
              child: Consumer(
                builder: (_, ref, _) => Text(
                  [
                    for (final row
                        in ref
                                .watch(eventsListProvider(_all, 'amy'))
                                .value
                                ?.items ??
                            const <DateCard>[])
                      '${row.uuid}:${row.myReply?.name}:${row.cancelled}',
                  ].join(' '),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text('d1:null:false d2:null:false d3:null:false'),
        findsOneWidget,
      );

      shown.value = false;
      await tester.pump();
      // Several: Riverpod only promises a paused listener the last one.
      app.changes.add(_attending('d1'));
      app.changes.add(
        const DateChanged(slug: 'swap', date: 'd2', cancelled: true),
      );
      app.changes.add(const EventRemoved('sale'));
      await tester.pump();
      expect(find.textContaining('d3'), findsOneWidget, reason: 'it is paused');

      shown.value = true;
      await tester.pump();
      await tester.pump();
      expect(find.text('d1:attending:false d2:null:true'), findsOneWidget);
      expect(app.api.callsTo('list'), hasLength(1));
    });
  });

  group('next event', () {
    final provider = nextEventProvider('amy');

    Future<_App> open([List<DateCard>? rows]) async {
      final app = _App();
      app.api.listResult = CursorPage(items: rows ?? [aCard(1), aCard(2)]);
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      return app;
    }

    DateCard? next(_App app) => app.container.read(provider).requireValue;
    int reads(_App app) => app.api.callsTo('list').length;

    test('is the first row of the upcoming list', () async {
      final app = await open();
      expect(next(app)?.uuid, 'd1');
      expect(app.api.callsTo('list').single.args, [_all]);
      expect(app.api.callsTo('nextPage'), isEmpty);
    });

    test('is null when nothing is coming up', () async {
      expect(next(await open(const [])), isNull);
    });

    test('takes in a reply and a photo without asking again', () async {
      final app = await open();
      app.changes
        ..add(_attending('d1'))
        ..add(const PhotoSaved(slug: 'swap', url: 'https://media.test/a.jpg'));
      expect(next(app)?.attendingCount, 5);
      expect(next(app)?.event.coverUrl, 'https://media.test/a.jpg');
      await pumpEventQueue();
      expect(reads(app), 1);
    });

    test('gives way at once when it is off or gone', () async {
      for (final change in const [
        DateChanged(slug: 'swap', date: 'd1', cancelled: true),
        DateRemoved(slug: 'swap', date: 'd1'),
        EventRemoved('swap'),
      ]) {
        final app = await open();
        final hold = app.api.hold('list');
        app.api.listResult = CursorPage(items: [aCard(3, slug: 'sale')]);
        app.changes.add(change);
        expect(app.container.read(provider).value, isNull);
        hold.complete();
        await pumpEventQueue();
        expect(next(app)?.uuid, 'd3', reason: '$change');
        expect(reads(app), 2);
      }
    });

    test('is asked for again after what may bring an earlier one', () async {
      for (final change in [
        EventReplaced(anEvent(slug: 'new')),
        DateSaved(slug: 'sale', row: aDate(2)),
        const DateChanged(slug: 'sale', date: 'd9', cancelled: false),
      ]) {
        final app = await open();
        app.api.listResult = CursorPage(items: [aCard(0, slug: 'new')]);
        app.changes.add(change);
        await pumpEventQueue();
        expect(next(app)?.uuid, 'd0', reason: '$change');
        expect(reads(app), 2);
      }
    });

    test('is not asked for again for another date or event', () async {
      final app = await open();
      app.changes
        ..add(_attending('d2'))
        ..add(const DateRemoved(slug: 'swap', date: 'd2'))
        ..add(const EventRemoved('sale'));
      await pumpEventQueue();
      expect(next(app)?.uuid, 'd1');
      expect(reads(app), 1);
    });

    test('an answer from before a change does not undo it', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1), aCard(2)]);
      final hold = app.api.hold('list');
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      app.changes
        ..add(const DateRemoved(slug: 'swap', date: 'd1'))
        ..add(_attending('d2'));
      hold.complete();
      await pumpEventQueue();
      expect(next(app)?.uuid, 'd2');
      expect(next(app)?.attendingCount, 5);
      expect(reads(app), 1);
    });

    test('an answer from before an edit is asked for again', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)]);
      final hold = app.api.hold('list');
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      app.changes.add(EventReplaced(anEvent(slug: 'new')));
      hold.complete();
      await pumpEventQueue();
      expect(reads(app), 2);
      expect(next(app)?.uuid, 'd1');
    });

    test('stays when asking again fails, and still takes changes', () async {
      final app = await open();
      app.api.failures['list'] = _gone;
      final notifier = app.container.read(provider.notifier);
      expect(await _failureOf(notifier.refresh()), _gone);
      expect(reads(app), 2);
      app.changes.add(_attending('d1'));
      expect(next(app)?.uuid, 'd1');
      expect(next(app)?.attendingCount, 5);
    });

    test('is asked for once for two at a time, unless refreshed', () async {
      final app = await open();
      final hold = app.api.hold('list');
      final notifier = app.container.read(provider.notifier);
      final both = [notifier.catchUp(), notifier.catchUp()];
      await pumpEventQueue();
      expect(reads(app), 2);
      // The one under way may be from before what asks for this.
      final fresh = notifier.refresh();
      hold.complete();
      await Future.wait([...both, fresh]);
      expect(reads(app), 3);
    });

    test('refreshed during the first read is read again', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)]);
      final hold = app.api.hold('list');
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      final fresh = app.container.read(provider.notifier).refresh();
      hold.complete();
      await fresh;
      await pumpEventQueue();
      expect(reads(app), 2);
      expect(next(app)?.uuid, 'd1');
    });

    testWidgets('refreshed between two tries is asked for at once', (
      tester,
    ) async {
      final app = _App();
      app.api
        ..failures['list'] = _offline
        ..listResult = CursorPage(items: [aCard(1)]);
      app.container.listen(provider, (_, _) {});
      await tester.pump();
      expect(reads(app), 1);
      expect(app.container.read(provider).isLoading, isTrue);
      app.api.failures.clear();
      await app.container.read(provider.notifier).refresh();
      await tester.pump();
      expect(reads(app), 2);
      expect(next(app)?.uuid, 'd1');
      // The try that was waiting does not come on top.
      await tester.pump(const Duration(seconds: 10));
      expect(reads(app), 2);
    });

    test('is read from the start after a first failure', () async {
      final app = _App();
      app.api
        ..failures['list'] = _gone
        ..listResult = CursorPage(items: [aCard(1)]);
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      expect(app.container.read(provider).hasError, isTrue);
      app.api.failures.clear();
      await app.container.read(provider.notifier).catchUp();
      expect(next(app)?.uuid, 'd1');
    });
  });

  group('event', () {
    test('an_older_read_does_not_undo_a_reply', () async {
      final app = _App();
      app.api.detailResult = anEvent(upcoming: [aDate(1)]);
      final first = app.api.hold('detail');
      final event = await app.openEvent();
      app.changes.add(_attending('d1'));
      first.complete();
      await pumpEventQueue();
      expect(app.date('d1')!.myReply, Reply.attending);

      // The same for a reload, with the reply given on the page.
      final gate = app.api.hold('detail');
      final refresh = event.refresh(null);
      app.api.replyResult = (attendingCount: 0, myReply: null);
      await app.openReplies().send(app.date('d1')!, Reply.attending);
      app.api.detailResult = anEvent(
        upcoming: [aDate(1, myReply: Reply.attending)],
      );
      gate.complete();
      await refresh;
      expect(app.date('d1')!.myReply, isNull);
      expect(app.date('d1')!.attendingCount, 0);
    });

    test('a change is never lost, however close to the answer', () async {
      // Whether it comes before, between or after the steps of taking it in.
      for (var steps = 0; steps < 25; steps++) {
        for (final reload in [false, true]) {
          final app = _App();
          app.api
            ..detailResult = anEvent(upcoming: [aDate(1)])
            ..listResult = CursorPage(items: [aCard(1)])
            ..attendeesResult = const CursorPage(items: [testHost]);
          final gates = [app.api.hold('detail'), app.api.hold('list')];
          final event = await app.openEvent();
          final list = await app.openList();
          if (reload) {
            for (final gate in gates) {
              gate.complete();
            }
            await pumpEventQueue();
            gates
              ..clear()
              ..addAll([app.api.hold('detail'), app.api.hold('list')]);
            event.refresh(null).ignore();
            list.refresh().ignore();
            // Both are asked for by then: a change from before that is in the
            // answer.
            await pumpEventQueue();
          }
          for (final gate in gates) {
            gate.complete();
          }
          for (var i = 0; i < steps; i++) {
            await null;
          }
          app.changes.add(_attending('d1'));
          await pumpEventQueue();
          final reason = '$steps steps, reload: $reload';
          expect(app.date('d1')!.myReply, Reply.attending, reason: reason);
          expect(
            app.list().items.single.myReply,
            Reply.attending,
            reason: reason,
          );
        }
      }
    });

    test('a date chosen at once goes with the first request', () async {
      final app = _App();
      app.api.detailResult = anEvent(upcoming: [aDate(1), aDate(90)]);
      final provider = eventDetailProvider('swap', 'amy');
      app.container.listen(provider, (_, _) {});
      await app.container.read(provider.notifier).load('d90');
      expect(app.api.callsTo('detail').single.args, ['swap', 'd90']);
      expect(app.date('d90'), isNotNull);
    });

    test('another date never shows a loading page', () async {
      final app = _App();
      app.api.detailResult = anEvent(upcoming: [aDate(1), aDate(2)]);
      final event = await app.openEvent();
      await event.load('d2');
      expect(app.api.callsTo('detail'), hasLength(1), reason: 'listed');

      app.api.detailResult = anEvent(upcoming: [aDate(1), aDate(90)]);
      final gate = app.api.hold('detail');
      final load = event.load('d90');
      expect(app.page, isA<AsyncData<EventDetail>>());
      gate.complete();
      await load;
      expect(app.date('d90'), isNotNull);

      // One the server does not know either is asked for once.
      await event.load('d99');
      await event.load('d99');
      expect(app.api.callsTo('detail'), hasLength(3));
    });

    test('a date chosen during the first read is looked up after it', () async {
      final app = _App();
      app.api.detailResult = anEvent(upcoming: [aDate(1)]);
      final gate = app.api.hold('detail');
      final event = await app.openEvent();
      final load = event.load('d90');
      gate.complete();
      await load;
      expect(
        [for (final call in app.api.callsTo('detail')) call.args.last],
        [null, 'd90'],
      );
    });

    for (final first in ['refresh', 'load']) {
      test(
        'a refresh fails with the load that overtakes it: $first ends first',
        () async {
          final app = _App();
          app.api.detailResult = anEvent(upcoming: [aDate(1)]);
          final event = await app.openEvent();
          final old = app.api.hold('detail');
          final refresh = _failureOf(event.refresh(null));
          await pumpEventQueue();
          final fresh = app.api.hold('detail');
          final load = _failureOf(event.load('d90'));
          await pumpEventQueue();
          // The refresh is answered, and the load is not.
          if (first == 'refresh') {
            old.complete();
            await pumpEventQueue();
          }
          app.api.failures['detail'] = _offline;
          fresh.complete();
          await pumpEventQueue();
          if (first == 'load') {
            app.api.failures.clear();
            old.complete();
          }
          expect(await load, _offline);
          expect(await refresh, _offline);
          expect(app.page, isA<AsyncData<EventDetail>>());
        },
      );
    }

    test('a date being read already is not asked for again', () async {
      final app = _App()..api.detailResult = anEvent(upcoming: [aDate(1)]);
      final event = await app.openEvent();
      app.api.detailResult = anEvent(upcoming: [aDate(1), aDate(90)]);
      final gate = app.api.hold('detail');
      final refresh = event.refresh('d90');
      final load = event.load('d90');
      await pumpEventQueue();
      expect(app.api.callsTo('detail'), hasLength(2));
      gate.complete();
      await Future.wait([refresh, load]);
      expect(app.date('d90'), isNotNull);

      // One of another date is no help.
      final other = event.refresh('d1');
      await Future.wait([other, event.load('d80')]);
      expect(app.api.callsTo('detail').map((call) => call.args.last), [
        null,
        'd90',
        'd1',
        'd80',
      ]);

      // Nor is one that has ended.
      await event.load('d70');
      await event.load('d80');
      expect(app.api.callsTo('detail'), hasLength(6));
    });

    test('a load says so when the read it waits for fails', () async {
      final app = _App()..api.detailResult = anEvent(upcoming: [aDate(1)]);
      final event = await app.openEvent();
      app.api.failures['detail'] = _offline;
      final refresh = _failureOf(event.refresh('d90'));
      final load = _failureOf(event.load('d90'));
      expect(await refresh, _offline);
      expect(await load, _offline);
      expect(app.api.callsTo('detail'), hasLength(2));
      app.api.failures.clear();
      await event.load('d90');
      expect(app.api.callsTo('detail'), hasLength(3));
    });

    test('a load that fails after a newer read has its date', () async {
      final app = _App();
      app.api.detailResult = anEvent(upcoming: [aDate(1)]);
      final event = await app.openEvent();
      final old = app.api.hold('detail');
      final load = _failureOf(event.load('d90'));
      await pumpEventQueue();
      app.api
        ..detailResult = anEvent(upcoming: [aDate(1), aDate(90)])
        ..hold('detail').complete();
      await event.reload();
      app.api.failures['detail'] = _offline;
      old.complete();
      expect(await load, isNull);
      expect(app.date('d90'), isNotNull);
    });

    test(
      'dates loaded during a reload do not bring a deleted one back',
      () async {
        final app = _App();
        app.api
          ..detailResult = anEvent(upcoming: [aDate(1), aDate(2)], count: 3)
          ..allDatesResult = [aDate(1), aDate(2), aDate(3)];
        final event = await app.openEvent();
        final gate = app.api.hold('allUpcomingDates');
        final all = event.loadAllDates();
        app.api.detailResult = anEvent(upcoming: [aDate(2)], count: 2);
        await event.refresh(null);
        // The held answer still has d1; the next one does not.
        final again = app.api.hold('allUpcomingDates');
        gate.complete();
        await pumpEventQueue();
        expect(app.date('d1'), isNull);
        app.api.allDatesResult = [aDate(2), aDate(3)];
        again.complete();
        await all;
        expect(
          [for (final row in app.page.requireValue.upcomingDates) row.uuid],
          ['d2', 'd3'],
        );
      },
    );

    test('a failed refresh keeps the page and says so', () async {
      final app = _App();
      app.api.detailResult = anEvent(upcoming: [aDate(1)]);
      final event = await app.openEvent();
      app.api.failures['detail'] = _offline;
      expect(await _failureOf(event.refresh(null)), _offline);
      expect(await _failureOf(event.load('d90')), _offline);
      expect(app.page, isA<AsyncData<EventDetail>>());
      expect(app.date('d1'), isNotNull);
    });

    test('an event found gone leaves the page and the list', () async {
      final app = _App();
      app.api
        ..detailResult = anEvent(upcoming: [aDate(1)])
        ..listResult = CursorPage(items: [aCard(1)]);
      await app.openList();
      final event = await app.openEvent();
      app.api.detailResult = null;
      await event.refresh(null);
      expect((app.page.error! as EventFailure).kind, FailureKind.gone);
      expect(app.ids, isEmpty);
    });

    test(
      'an edit made elsewhere shows, and keeps the date on screen',
      () async {
        final app = _App();
        app.api.detailResult = anEvent(upcoming: [aDate(20)], past: [aDate(1)]);
        final event = await app.openEvent();
        await event.load('d1');
        app.changes.add(
          EventReplaced(anEvent(upcoming: [aDate(20), aDate(21)], past: [])),
        );
        expect(app.date('d21'), isNotNull);
        expect(app.date('d1'), isNotNull);
      },
    );

    test('every date can be loaded, with the changes made meanwhile', () async {
      final app = _App();
      app.api
        ..detailResult = anEvent(upcoming: [aDate(1)], count: 4)
        ..allDatesResult = [for (var i = 1; i < 5; i++) aDate(i)];
      final event = await app.openEvent();
      final gate = app.api.hold('allUpcomingDates');
      final both = [event.loadAllDates(), event.loadAllDates()];
      app.changes
        ..add(_attending('d3'))
        ..add(const DateRemoved(slug: 'swap', date: 'd4'));
      gate.complete();
      await Future.wait(both);
      expect(app.api.callsTo('allUpcomingDates'), hasLength(1));
      expect(
        [for (final row in app.page.requireValue.upcomingDates) row.uuid],
        ['d1', 'd2', 'd3'],
      );
      expect(app.date('d3')!.myReply, Reply.attending);

      // A reload lists the first ones only: those loaded stay.
      app.api.detailResult = anEvent(upcoming: [aDate(1)], count: 3);
      await event.refresh(null);
      expect(app.date('d3'), isNotNull);

      app.api.failures['allUpcomingDates'] = _offline;
      expect(await _failureOf(event.loadAllDates()), _offline);
      expect(app.date('d3'), isNotNull);
    });

    test('a report is not undone by an older read', () async {
      final app = _App();
      app.api.detailResult = anEvent(upcoming: [aDate(1)]);
      final event = await app.openEvent();
      final gate = app.api.hold('detail');
      final refresh = event.refresh(null);
      event.markReported();
      expect(app.page.requireValue.hasReported, isTrue);
      gate.complete();
      await refresh;
      expect(app.page.requireValue.hasReported, isTrue);
    });
  });

  group('replies', () {
    Future<_App> open({List<EventDateRow>? upcoming}) async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1), aCard(2)])
        ..detailResult = anEvent(upcoming: upcoming ?? [aDate(1), aDate(2)]);
      await app.openList();
      await app.openEvent();
      app.openReplies();
      return app;
    }

    Future<void> press(_App app, String date) => app.container
        .read(eventRepliesProvider('swap', 'amy').notifier)
        .send(app.date(date)!, Reply.attending);

    test('a_refused_reply_goes_back', () async {
      final app = await open();
      app.api.failures['reply'] = _offline;
      final gate = app.api.hold('reply');
      final sent = press(app, 'd1');
      expect(app.replies.withReply(app.date('d1')!).myReply, Reply.attending);
      expect(app.replies.withReply(app.date('d2')!).myReply, isNull);
      gate.complete();
      await sent;
      expect(app.replies.withReply(app.date('d1')!).myReply, isNull);
      expect(
        app.replies.failureFor('d1'),
        'Your reply was not saved. Check your connection.',
      );
      expect(app.replies.failureFor('d2'), isNull);

      app.api.failures.clear();
      await press(app, 'd1');
      expect(app.replies.failureFor('d1'), isNull);
      expect(app.date('d1')!.myReply, Reply.attending);
    });

    test('two_quick_presses_send_one_request', () async {
      final app = await open();
      await Future.wait([press(app, 'd1'), press(app, 'd1')]);
      expect(app.api.callsTo('reply'), hasLength(1));
    });

    test('pressing the given reply withdraws it', () async {
      final app = await open(upcoming: [aDate(1, myReply: Reply.attending)]);
      app.api.replyResult = (attendingCount: 0, myReply: null);
      await press(app, 'd1');
      expect(app.api.callsTo('reply').single.args, ['swap', 'd1', null]);
      expect(app.date('d1')!.myReply, isNull);
    });

    test('a_new_viewer_never_sees_the_last_ones_reply', () async {
      final app = await open();
      final gate = app.api.hold('reply');
      final sent = press(app, 'd1');
      app.signIn('ben');
      await app.openList(viewer: 'ben');
      await app.openEvent(viewer: 'ben');
      final ben = eventRepliesProvider('swap', 'ben');
      app.openReplies(viewer: 'ben');
      gate.complete();
      await sent;
      await pumpEventQueue();

      expect(app.list(viewer: 'ben').items.first.myReply, isNull);
      final event = app.container.read(eventDetailProvider('swap', 'ben'));
      expect(event.requireValue.upcomingDates.first.myReply, isNull);
      expect(
        app.container
            .read(ben)
            .withReply(event.requireValue.upcomingDates.first)
            .myReply,
        isNull,
      );
      expect(app.changes.since(0), isEmpty);

      // Nor does a refusal reach them.
      app.signIn('amy');
      await pumpEventQueue();
      final refusal = app.api.hold('reply');
      app.api.failures['reply'] = _gone;
      final refused = press(app, 'd1');
      app.signIn('ben');
      final reads = app.api.callsTo('detail').length;
      refusal.complete();
      await refused;
      expect(app.changes.since(0), isEmpty);
      expect(app.api.callsTo('detail').length, reads);
    });

    test('options asked for again never come from a new viewer', () async {
      final app = _App();
      final provider = eventOptionsProvider('amy');
      app.api.failures['options'] = _offline;
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      app.signIn('ben');
      app.api
        ..failures.clear()
        ..optionsResult = const EventOptions(canCreate: true);
      app.container.invalidate(provider);
      await pumpEventQueue();
      expect(app.container.read(provider).value, isNull);
      expect(app.api.callsTo('options'), hasLength(1));
      app.signIn('amy');
      await pumpEventQueue();
      expect(app.container.read(provider).requireValue.canCreate, isTrue);
    });

    test('nothing is read for a viewer who is not signed in', () async {
      final app = _App();
      await app.openList(viewer: 'ben');
      await app.openEvent(viewer: 'ben');
      expect(app.api.calls, isEmpty);
      app.signIn('ben');
      await pumpEventQueue();
      expect(app.api.calls, hasLength(2));
    });

    test("another viewer's changes never reach a list left behind", () async {
      final app = await open();
      app.signIn('ben');
      app.changes.add(_attending('d1'));
      await pumpEventQueue();
      app.signIn('amy');
      await pumpEventQueue();
      expect(app.list().items.first.myReply, isNull);
    });

    test('a reply answered after the page closed reaches the list', () async {
      final app = _App();
      app.api.listResult = CursorPage(items: [aCard(1)]);
      await app.openList();
      final gate = app.api.hold('reply');
      final provider = eventRepliesProvider('swap', 'amy');
      final screen = app.container.listen(provider, (_, _) {});
      final sent = app.container
          .read(provider.notifier)
          .send(aDate(1), Reply.attending);
      screen.close();
      await app.container.pump();
      // Back on the page, the reply still shows, and is not sent twice.
      final back = app.container.listen(provider, (_, _) {});
      expect(back.read().withReply(aDate(1)).myReply, Reply.attending);
      await app.container
          .read(provider.notifier)
          .send(aDate(1), Reply.attending);
      back.close();
      gate.complete();
      await sent;
      expect(app.api.callsTo('reply'), hasLength(1));
      expect(app.list().items.single.myReply, Reply.attending);
      await app.container.pump();
      expect(app.container.read(provider.exists), isFalse);
    });

    test('a date cancelled meanwhile turns on the page and the list', () async {
      final app = await open();
      app.api
        ..failures['reply'] = _refused('date_cancelled')
        ..failures['detail'] = _offline;
      await press(app, 'd1');
      expect(app.date('d1')!.cancelled, isTrue);
      expect(app.list().items.first.cancelled, isTrue);
      expect(app.replies.failureFor('d1'), 'Refused: date_cancelled.');
      expect(app.replies.failure!.isClosed, isTrue);
    });

    for (final refusal in [_gone, _refused('date_cancelled')]) {
      for (final fails in [false, true]) {
        for (final first in ['load', 'refusal']) {
          test(
            'a date chosen is not lost to a refusal: '
            '${refusal.kind.name}, $first asks first, fails: $fails',
            () async {
              final app = await open();
              app.api
                ..failures['reply'] = refusal
                ..detailResult = anEvent(
                  upcoming: [aDate(2), aDate(90)],
                  count: 70,
                );
              final event = app.container.read(
                eventDetailProvider('swap', 'amy').notifier,
              );
              final reply = app.api.hold('reply');
              final sent = press(app, 'd1');
              final gate = app.api.hold('detail');
              late final Future<EventFailure?> load;
              if (first == 'load') load = _failureOf(event.load('d90'));
              reply.complete();
              await pumpEventQueue();
              if (first == 'refusal') load = _failureOf(event.load('d90'));
              await pumpEventQueue();
              if (fails) app.api.failures['detail'] = _offline;
              gate.complete();
              await sent;
              expect(await load, fails ? _offline : isNull);
              // The date chosen is in the newest request, whichever that is.
              expect(app.api.callsTo('detail').last.args, ['swap', 'd90']);
              expect(app.date('d90'), fails ? isNull : isNotNull);
            },
          );
        }
      }
    }

    test('a cancelled event is read again, and so is the list', () async {
      final app = await open();
      app.api
        ..failures['reply'] = _refused('not_live')
        ..detailResult = anEvent(
          status: EventStatus.cancelled,
          upcoming: [aDate(1, cancelled: true)],
        )
        ..listResult = const CursorPage(items: []);
      await press(app, 'd1');
      await pumpEventQueue();
      expect(app.page.requireValue.status, EventStatus.cancelled);
      expect(app.ids, isEmpty);
    });

    test(
      'a date taken off leaves the page and the list, not its event',
      () async {
        final app = await open();
        app.api
          ..failures['reply'] = _gone
          ..detailResult = anEvent(upcoming: [aDate(2)]);
        await press(app, 'd1');
        // Read again for the date on screen: the refusal has said enough of d1.
        expect(app.api.callsTo('detail').last.args, ['swap', null]);
        expect(app.date('d1'), isNull);
        expect(app.ids, ['d2']);
        // For whichever date shows now.
        expect(
          app.replies.failureFor('d2'),
          'The date you replied to was taken off.',
        );
        app.container
            .read(eventRepliesProvider('swap', 'amy').notifier)
            .leaveDate();
        expect(app.replies.failureFor('d2'), isNull);
      },
    );

    test('so does one past the dates an event lists', () async {
      final app = await open(upcoming: [aDate(1), aDate(90)]);
      app.api
        ..failures['reply'] = _gone
        ..detailResult = anEvent(upcoming: [aDate(1)], count: 9);
      await press(app, 'd90');
      expect(app.date('d90'), isNull);
    });

    test('with no answer, the refusal is all there is to go by', () async {
      final app = await open();
      app.api
        ..failures['reply'] = _gone
        ..failures['detail'] = _offline;
      await press(app, 'd1');
      expect(app.date('d1'), isNull);
      expect(app.page.requireValue.nextDate!.uuid, 'd2');
      expect(app.ids, ['d2']);
    });

    test('an event that is gone leaves both', () async {
      final app = await open();
      app.api
        ..failures['reply'] = _gone
        ..detailResult = null;
      await press(app, 'd1');
      expect((app.page.error! as EventFailure).kind, FailureKind.gone);
      expect(app.ids, isEmpty);
    });

    test('a thread with no event page open tells them apart too', () async {
      final app = _App();
      app.api
        ..listResult = CursorPage(items: [aCard(1), aCard(2)])
        ..failures['reply'] = _gone
        ..detailResult = anEvent(upcoming: [aDate(2)]);
      await app.openList();
      final replies = app.openReplies();
      await replies.send(aDate(1), Reply.attending);
      expect(app.ids, ['d2']);
      app.api.detailResult = null;
      await replies.send(aDate(2), Reply.attending);
      expect(app.ids, isEmpty);
    });
  });

  group('attendees', () {
    final provider = eventAttendeesProvider('swap', 'd1', 'amy');
    const ann = MemberCard(username: 'ann');
    const bob = MemberCard(username: 'bob');
    const amy = MemberCard(username: 'amy');

    test('are read again after a reply on their date only', () async {
      final app = _App();
      app.api
        ..attendeesResult = const CursorPage(items: [ann], next: 'p2')
        ..attendeePages['p2'] = const CursorPage(items: [ann, bob]);
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      List<String> names() => [
        for (final m in app.container.read(provider).requireValue.items)
          m.username,
      ];
      await app.container.read(provider.notifier).loadMore();
      expect(names(), ['ann', 'bob']);

      app.changes.add(_attending('d2'));
      app.changes.add(
        const DateChanged(slug: 'swap', date: 'd1', cancelled: true),
      );
      await pumpEventQueue();
      expect(app.api.callsTo('attendees'), hasLength(2));

      app.api.attendeesResult = const CursorPage(items: [amy, ann], next: 'p2');
      app.changes.add(_attending('d1'));
      expect(names(), ['ann', 'bob'], reason: 'kept meanwhile');
      await pumpEventQueue();
      expect(names(), ['amy', 'ann']);
      await app.container.read(provider.notifier).loadMore();
      expect(names(), ['amy', 'ann', 'bob']);
    });

    test('a reply is never missed, however close to the answer', () async {
      for (var steps = 0; steps < 25; steps++) {
        final app = _App();
        app.container.listen(provider, (_, _) {});
        await pumpEventQueue();
        final gate = app.api.hold('attendees');
        app.changes.add(_attending('d1'));
        app.api.attendeesResult = const CursorPage(items: [ann]);
        gate.complete();
        for (var i = 0; i < steps; i++) {
          await null;
        }
        app.changes.add(_attending('d1'));
        app.api.attendeesResult = const CursorPage(items: [ann, bob]);
        await pumpEventQueue();
        expect(app.api.callsTo('attendees'), hasLength(3), reason: '$steps');
      }
    });

    test('catch up after a failure', () async {
      final app = _App();
      app.api.attendeesResult = const CursorPage(items: [ann]);
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      app.api.failures['attendees'] = _offline;
      app.changes.add(_attending('d1'));
      await pumpEventQueue();
      app.api
        ..failures.clear()
        ..attendeesResult = const CursorPage(items: [amy, ann]);
      await app.container.read(provider.notifier).catchUp();
      expect(app.container.read(provider).requireValue.items, [amy, ann]);
    });

    test('are read again after a block, not after a mute', () async {
      final app = _App();
      app.api.attendeesResult = const CursorPage(items: [ann, bob]);
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      app.mute();
      await pumpEventQueue();
      expect(app.api.callsTo('attendees'), hasLength(1));
      app.api.attendeesResult = const CursorPage(items: [ann]);
      app.block();
      await pumpEventQueue();
      expect(app.api.callsTo('attendees'), hasLength(2));
      expect(app.container.read(provider).requireValue.items, [ann]);
    });

    test('asked for before a block are asked for again', () async {
      final app = _App();
      final gate = app.api.hold('attendees');
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      app.block();
      gate.complete();
      await pumpEventQueue();
      expect(app.api.callsTo('attendees'), hasLength(2));
    });

    test('asked for before a reply are asked for again', () async {
      final app = _App();
      final gate = app.api.hold('attendees');
      app.container.listen(provider, (_, _) {});
      await pumpEventQueue();
      app.changes.add(_attending('d1'));
      gate.complete();
      await pumpEventQueue();
      expect(app.api.callsTo('attendees'), hasLength(2));
    });
  });
}
