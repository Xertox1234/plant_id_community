// The event of a forum topic: as the server tells it, and with the changes made
// while a topic was being read.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/models/thread_event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/forum/models/forum_topic.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/forum/services/forum_api.dart';
import 'package:plant_community_mobile/services/auth_service.dart';

import '../forum/support/forum_test_support.dart';
import 'event_test.dart' show recorded;
import 'support/event_builders.dart';
import 'support/fake_events_api.dart';

const _slug = 'swap-ab12cd';
const _dec26 = '2026-12-26';
const _jan2 = '2027-01-02';

class _Viewer extends Notifier<String?> {
  @override
  String? build() => 'amy';

  void set(String? viewer) => state = viewer;
}

final _viewer = NotifierProvider<_Viewer, String?>(_Viewer.new);

/// A forum that answers each read when the test says so.
class _SlowForum extends FakeForumApi {
  final List<Completer<ForumTopicDetail>> reads = [];

  @override
  Future<ForumTopicDetail> fetchTopicDetail(int topicId, {bool peek = false}) {
    fetchTopicDetailCalls++;
    if (peek) peekCalls++;
    final read = Completer<ForumTopicDetail>();
    reads.add(read);
    return read.future;
  }
}

class _App {
  _App() {
    addTearDown(container.dispose);
    container.listen(topicDetailProvider(10, 'amy'), (_, _) {});
  }

  final forum = _SlowForum();
  final events = FakeEventsApi();
  late final container = ProviderContainer(
    overrides: [
      eventsApiProvider.overrideWithValue(events),
      forumApiProvider.overrideWithValue(forum),
      forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
      authServiceProvider.overrideWith(() => FakeAuthService(loggedIn: true)),
    ],
  );

  EventChanges get changes => container.read(eventChangesProvider.notifier);
  TopicDetail get topic =>
      container.read(topicDetailProvider(10, 'amy').notifier);
  ThreadEvent? get shown =>
      container.read(topicDetailProvider(10, 'amy')).requireValue.event;
  LiveThreadEvent get live => shown! as LiveThreadEvent;

  /// [isBlocked]: the viewer has blocked the topic's author, who is the host.
  Future<void> answer(
    int read,
    ThreadEvent? event, {
    bool isBlocked = false,
  }) async {
    forum.reads[read].complete(topicDetail(event: event, isBlocked: isBlocked));
    await pumpEventQueue();
  }

  Future<void> open(ThreadEvent? event) async {
    await pumpEventQueue();
    await answer(0, event);
  }

  void change(EventChange change) => changes.add(change);

  Future<void> block({bool blocked = true}) async {
    container
        .read(authorBlockChangesProvider.notifier)
        .emit(username: 'alice', blocked: blocked);
    await pumpEventQueue();
  }
}

const _attending = DateChanged(
  slug: _slug,
  date: _dec26,
  attendingCount: 19,
  myReply: Reply.attending,
  replyKnown: true,
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('parsing', () {
    Map<String, dynamic> json(Map<String, Object?> more) => {
      ...recorded('recurring_event'),
      'ended': false,
      'last_date': null,
      ...more,
    };

    test('a_live_event', () {
      final event = ThreadEvent.fromJson(json({}))! as LiveThreadEvent;
      expect(event.summary.title, 'Riverside Farmers Market');
      expect(event.summary.status, EventStatus.live);
      expect(event.ended, isFalse);
      expect(event.nextDate!.localStart, '2026-12-26T09:00');
      expect(event.lastDate, isNull);
    });

    test('one_that_is_over', () {
      final last = (json({})['next_date'] as Map<String, dynamic>);
      final event =
          ThreadEvent.fromJson(
                json({'ended': true, 'next_date': null, 'last_date': last}),
              )!
              as LiveThreadEvent;
      expect(event.ended, isTrue);
      expect(event.nextDate, isNull);
      expect(event.lastDate!.localStart, '2026-12-26T09:00');
    });

    test('a_removed_one', () {
      expect(
        ThreadEvent.fromJson({'status': 'removed'}),
        isA<RemovedThreadEvent>(),
      );
    });

    test('none', () {
      expect(ThreadEvent.fromJson(null), isNull);
      expect(ThreadEvent.fromJson('x'), isNull);
      expect(ThreadEvent.fromJson(<String, dynamic>{}), isNull);
    });

    test('a_topic_carries_it', () {
      final topic = ForumTopicDetail.fromJson({
        'id': 10,
        'title': 'T',
        'slug': 't',
        'board': {'id': 1, 'slug': 'b', 'title': 'B'},
        'created_at': '2026-01-01T00:00:00Z',
        'event': {'status': 'removed'},
      });
      expect(topic.event, isA<RemovedThreadEvent>());
      expect(topic.copyWith(isPinned: true).event, isA<RemovedThreadEvent>());
      expect(topic.copyWith(clearEvent: true).event, isNull);
    });
  });

  group('changes', () {
    test('a_reply_shows_and_the_first_read_does_not_undo_it', () async {
      final app = _App();
      await pumpEventQueue();
      app.change(_attending);
      await app.answer(0, aThreadEvent(next: aMarketDay(_dec26)));
      expect(app.live.nextDate!.myReply, Reply.attending);
      expect(app.live.nextDate!.attendingCount, 19);
    });

    test('a_reply_made_elsewhere_shows', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      app.change(_attending);
      await pumpEventQueue();
      expect(app.live.nextDate!.myReply, Reply.attending);
      expect(app.forum.reads, hasLength(1));
    });

    test('another_event_or_date_changes_nothing', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      final before = app.live;
      app
        ..change(const EventRemoved('other'))
        ..change(
          const DateChanged(slug: _slug, date: _jan2, attendingCount: 3),
        );
      await pumpEventQueue();
      expect(app.live, same(before));
      expect(app.forum.reads, hasLength(1));
    });

    test('an_older_read_does_not_undo_a_newer_one', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      final older = TopicRead(app.container.read);
      final newer = TopicRead(app.container.read);
      app.topic.applyPeek(
        topicDetail(event: aThreadEvent(status: EventStatus.cancelled)),
        newer,
      );
      app.topic.applyPeek(
        topicDetail(
          replyCount: 9,
          event: aThreadEvent(next: aMarketDay(_dec26)),
        ),
        older,
      );
      expect(app.live.summary.status, EventStatus.cancelled);
      expect(
        app.container.read(topicDetailProvider(10, 'amy')).value!.replyCount,
        9,
        reason: 'only the event is held back',
      );
    });

    test('a_read_for_another_viewer_is_dropped', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      app.container.read(_viewer.notifier).set('ben');
      final bens = TopicRead(app.container.read);
      app.topic.applyPeek(
        topicDetail(
          event: aThreadEvent(
            next: aMarketDay(_dec26, myReply: Reply.attending),
          ),
        ),
        bens,
      );
      expect(app.live.nextDate!.myReply, isNull);
    });

    test('a_cancelled_date_has_the_next_one_read', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      app.change(const DateChanged(slug: _slug, date: _dec26, cancelled: true));
      await pumpEventQueue();
      expect(app.forum.peekCalls, 1);
      expect(app.live.nextDate!.uuid, _dec26, reason: 'until that is known');
      await app.answer(1, aThreadEvent(next: aMarketDay(_jan2)));
      expect(app.live.nextDate!.uuid, _jan2);
    });

    test('a_date_taken_off_during_the_first_read_has_it_read_again', () async {
      final app = _App();
      await pumpEventQueue();
      app.change(const DateRemoved(slug: _slug, date: _dec26));
      await app.answer(0, aThreadEvent(next: aMarketDay(_dec26)));
      expect(app.forum.peekCalls, 1);
      await app.answer(1, aThreadEvent(next: aMarketDay(_jan2)));
      expect(app.live.nextDate!.uuid, _jan2);
    });

    test('a_failed_second_read_keeps_the_first', () async {
      final app = _App();
      await pumpEventQueue();
      app
        ..change(const PhotoSaved(slug: _slug, url: 'https://x/y.jpg'))
        ..change(const DateRemoved(slug: _slug, date: _dec26));
      await app.answer(0, aThreadEvent(next: aMarketDay(_dec26)));
      app.change(_attending);
      app.forum.reads[1].completeError(Exception('x'));
      await pumpEventQueue();
      expect(app.live.summary.coverUrl, 'https://x/y.jpg');
      expect(app.live.nextDate!.myReply, Reply.attending);
      expect(app.forum.reads, hasLength(2));
      expect(app.forum.peekCalls, 1, reason: 'the second is not a view');
    });

    test('a_changed_time_shows_and_the_order_is_read_again', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      app.change(
        DateSaved(
          slug: _slug,
          row: aMockDate(
            _dec26,
            start: '2026-12-26T11:00',
            end: '2026-12-26T15:00',
          ),
        ),
      );
      await pumpEventQueue();
      expect(app.live.nextDate!.localStart, '2026-12-26T11:00');
      expect(app.forum.peekCalls, 1);
    });

    test('a_gone_event_is_read_again_for_why', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      app.change(const EventRemoved(_slug));
      await pumpEventQueue();
      expect(app.shown, isA<LiveThreadEvent>());
      await app.answer(1, const RemovedThreadEvent());
      expect(app.shown, isA<RemovedThreadEvent>());
    });

    test('an_event_hidden_from_the_viewer_goes', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      app.change(const EventRemoved(_slug));
      await pumpEventQueue();
      await app.answer(1, null);
      expect(app.shown, isNull);
    });

    test('a_failed_reread_keeps_what_was_there', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      final reread = app.topic.rereadEvent();
      app.forum.reads[1].completeError(Exception('x'));
      await reread;
      expect(app.live.nextDate!.uuid, _dec26);
    });

    test('an_edited_event_shows', () async {
      final app = _App();
      await app.open(aThreadEvent(next: aMarketDay(_dec26)));
      app
        ..change(
          EventReplaced(
            aMockEvent(title: 'Moved', upcoming: [aMarketDay(_jan2)]),
          ),
        )
        ..change(const PhotoSaved(slug: _slug, url: 'https://x/y.jpg'));
      await pumpEventQueue();
      expect(app.live.summary.title, 'Moved');
      expect(app.live.summary.coverUrl, 'https://x/y.jpg');
      expect(app.live.nextDate!.uuid, _jan2);
      expect(app.live.ended, isFalse);
      app.change(
        EventReplaced(
          aMockEvent(
            past: [
              aMarketDay('2026-12-19', cancelled: true),
              aMarketDay('2026-12-12'),
            ],
          ),
        ),
      );
      await pumpEventQueue();
      expect(app.live.nextDate, isNull);
      expect(app.live.ended, isTrue);
      expect(app.live.lastDate!.uuid, '2026-12-12');
      expect(app.forum.reads, hasLength(1));
    });
  });

  group('a block', () {
    final market = aThreadEvent(next: aMarketDay(_dec26));

    test('takes the event from the thread, and an unblock brings it '
        'back', () async {
      final app = _App();
      await app.open(market);
      await app.block();
      expect(app.forum.peekCalls, 1);
      await app.answer(1, null, isBlocked: true);
      expect(app.shown, isNull);

      await app.block(blocked: false);
      expect(app.forum.peekCalls, 2);
      await app.answer(2, market);
      expect(app.shown, isA<LiveThreadEvent>());
    });

    test('is not answered by a reread already on its way', () async {
      final app = _App();
      await app.open(market);
      final before = app.topic.rereadEvent();
      await app.block();
      expect(app.forum.peekCalls, 2);
      await app.answer(2, null, isBlocked: true);
      await app.answer(1, market);
      await before;
      expect(app.shown, isNull);
    });

    test('taken back at once has it read once more', () async {
      final app = _App();
      await app.open(market);
      await app.block();
      await app.block(blocked: false);
      await app.answer(1, null, isBlocked: true);
      await app.answer(2, market);
      expect(app.shown, isA<LiveThreadEvent>());
    });

    test('made during the first read has it read again', () async {
      final app = _App();
      await pumpEventQueue();
      await app.block();
      await app.answer(0, market);
      expect(app.forum.peekCalls, 1);
      await app.answer(1, null, isBlocked: true);
      expect(app.shown, isNull);
    });

    test('from before the thread was opened can be taken back', () async {
      final app = _App();
      await pumpEventQueue();
      await app.answer(0, null, isBlocked: true);
      await app.block(blocked: false);
      expect(app.forum.peekCalls, 1);
      await app.answer(1, market);
      expect(app.shown, isA<LiveThreadEvent>());
    });

    test('asks nothing for a thread without an event', () async {
      final app = _App();
      await app.open(null);
      await app.block();
      await app.block(blocked: false);
      expect(app.forum.reads, hasLength(1));
    });

    test('is not a mute, which asks nothing', () async {
      final app = _App();
      await app.open(market);
      app.container
          .read(authorMuteChangesProvider.notifier)
          .emit(username: 'alice', muted: true);
      await pumpEventQueue();
      expect(app.forum.reads, hasLength(1));
      expect(app.shown, isA<LiveThreadEvent>());
    });
  });
}
