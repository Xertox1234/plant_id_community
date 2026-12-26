// The host's actions without a screen: what they ask for, and what the page
// and the list are told.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/event_forms.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/providers/host_actions.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/event_errors.dart';
import 'package:plant_community_mobile/features/events/utils/event_form.dart';
import 'package:plant_community_mobile/features/events/utils/event_rows.dart';
import 'package:plant_community_mobile/features/events/utils/events_clock.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';

import 'support/event_builders.dart';
import 'support/fake_events_api.dart';
import 'support/form_app.dart' show aHostedEvent, formOptions, formSlug;
import 'support/host_market.dart' show conflict, forbidden, goneAway, lost;

EventDateRow _row(int n, {bool off = false}) {
  final day = DateTime.utc(2027, 1, 1 + 7 * n);
  final key = day.toIso8601String().substring(0, 10);
  return aMockDate(
    'd$n',
    start: '${key}T09:00',
    end: '${key}T15:00',
    cancelled: off,
    canRestore: off,
  );
}

/// 70 weekly dates, of which an answer lists the first 60, and [also].
EventDetail _event({
  EventStatus status = EventStatus.live,
  Set<int> off = const {},
  List<EventDateRow> also = const [],
}) {
  final isOff = status == EventStatus.cancelled;
  return aMockEvent(
    slug: 'swap',
    title: 'The market',
    status: status,
    canEdit: true,
    upcoming: [
      for (var n = 1; n <= 60; n++) _row(n, off: isOff || off.contains(n)),
      ...also,
    ],
    count: 70,
  );
}

const _cancelAll = (act: HostAct.cancel, row: null);
const _restoreAll = (act: HostAct.restore, row: null);

class _Viewer extends Notifier<String?> {
  @override
  String? build() => 'amy';

  void set(String? viewer) => state = viewer;
}

class _App {
  _App({EventDetail? event, this.slug = 'swap'}) {
    addTearDown(container.dispose);
    api
      ..detailResult = event ?? _event()
      ..listResult = CursorPage(items: [aCard(1, slug: slug)]);
  }

  static final _viewer = NotifierProvider<_Viewer, String?>(_Viewer.new);

  final String slug;
  DateTime Function() now = () => DateTime.utc(2027, 1, 2);

  final api = FakeEventsApi();
  late final container = ProviderContainer(
    overrides: [
      eventsApiProvider.overrideWithValue(api),
      forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
      viewerZoneProvider.overrideWith((ref) async => 'America/Edmonton'),
      eventsClockProvider.overrideWithValue(() => now()),
    ],
  );

  late final page = eventDetailProvider(slug, 'amy');
  late final provider = hostActionsProvider(slug, 'amy', 'page');
  final list = eventsListProvider(const EventFilters(), 'amy');

  void signIn(String viewer) => container.read(_viewer.notifier).set(viewer);

  late ProviderSubscription<HostSaid?> screen;

  Future<HostActions> open() async {
    screen = container.listen(provider, (_, _) {});
    container
      ..listen(page, (_, _) {})
      ..listen(viewerZoneProvider, (_, _) {});
    await pumpEventQueue();
    api.calls.clear();
    return container.read(provider.notifier);
  }

  EventChanges get changes => container.read(eventChangesProvider.notifier);
  DateCard get card => container.read(list).requireValue.items.single;
  EventDetail get event => container.read(page).requireValue;
  EventDateRow? date(String uuid) => findDate(event, uuid);
  String? get said => container.read(provider)?.text;
}

void main() {
  test('a date past those listed is looked up, and stays', () async {
    final app = _App(event: _event(also: [_row(66), _row(68)]));
    final actions = await app.open();
    app.api
      ..actionResult = _event()
      ..detailResult = _event(also: [_row(66, off: true)]);
    final failure = await actions.run((
      act: HostAct.cancel,
      row: _row(66),
    ), shown: _row(66));
    expect(failure, isNull);
    expect(app.api.callsTo('detail').single.args, ['swap', 'd66']);
    expect(app.date('d66')!.cancelled, isTrue);
    // Another date loaded that far is right still.
    expect(app.date('d68'), isNotNull);
    expect(app.said, 'Fri, Apr 7, 2028 is cancelled.');
  });

  test('without that look-up it is shown as it most likely is', () async {
    final app = _App(event: _event(also: [_row(66, off: true)]));
    final actions = await app.open();
    app.api
      ..actionResult = _event()
      ..failures['detail'] = lost;
    await actions.run((
      act: HostAct.restore,
      row: _row(66, off: true),
    ), shown: _row(1));
    expect(app.date('d66')!.cancelled, isFalse);
    expect(app.date('d66')!.canRestore, isFalse);
    expect(
      app.said,
      'Fri, Apr 7, 2028 is back on. Pull down to check its times.',
    );
  });

  test('the date shown stays through the whole event going off', () async {
    final app = _App(event: _event(also: [_row(66), _row(68)]));
    final actions = await app.open();
    app.api
      ..actionResult = _event(status: EventStatus.cancelled)
      ..failures['detail'] = lost;
    await actions.run(_cancelAll, shown: _row(66));
    expect(app.date('d66')!.cancelled, isTrue);
    expect(app.date('d66')!.canRestore, isFalse);
    // Loaded before, it would still say that it is on.
    expect(app.date('d68'), isNull);
    expect(app.said, 'The market is cancelled.');
  });

  test('and through it coming back on, with a doubt', () async {
    final app = _App(
      event: _event(status: EventStatus.cancelled, also: [_row(66, off: true)]),
    );
    final actions = await app.open();
    app.api
      ..actionResult = _event()
      ..failures['detail'] = lost;
    await actions.run(_restoreAll, shown: _row(66, off: true));
    expect(app.date('d66')!.cancelled, isFalse);
    expect(
      app.said,
      'The market is back on. Any dates cancelled on their own stay off. We '
      'couldn’t check Fri, Apr 7, 2028. Pull down to see if it’s back on.',
    );
  });

  test('a date the event no longer has goes', () async {
    final app = _App(event: _event(also: [_row(66)]));
    final actions = await app.open();
    app.api
      ..failures['cancelDate'] = conflict('not_in_schedule')
      ..detailResult = _event();
    await actions.run((act: HostAct.cancel, row: _row(66)), shown: _row(66));
    expect(app.said, 'Fri, Apr 7, 2028 was taken off.');
    expect(app.date('d66'), isNull);
    expect(app.event.upcomingDatesCount, 70);
  });

  test('someone else was first', () async {
    final app = _App();
    final actions = await app.open();
    app.api
      ..failures['cancel'] = conflict('not_live')
      ..detailResult = _event(status: EventStatus.cancelled);
    expect(await actions.run(_cancelAll, shown: _row(1)), isNull);
    expect(app.said, 'The market is cancelled.');
  });

  test('a refusal says why, for the event as it is now', () async {
    final app = _App();
    final actions = await app.open();
    app.api.failures['restoreDate'] = conflict('date_over');
    app.api.detailResult = _event(off: {1});
    await actions.run((
      act: HostAct.restore,
      row: _row(1, off: true),
    ), shown: _row(1));
    expect(app.said, 'Fri, Jan 8 is over, so it can’t come back on.');
    expect(app.date('d1')!.cancelled, isTrue);
  });

  test('one that did not go through can be tried again', () async {
    final app = _App();
    final actions = await app.open();
    app.api.failures['cancel'] = lost;
    expect(
      await actions.run(_cancelAll, shown: _row(1)),
      'That didn’t go through, so it’s still on. Try again.',
    );
    expect(app.said, isNull);
  });

  test('nothing is claimed when nothing is known', () async {
    final app = _App();
    final actions = await app.open();
    app.api
      ..failures['cancel'] = lost
      ..failures['detail'] = lost;
    expect(
      await actions.run(_cancelAll, shown: _row(1)),
      'We couldn’t confirm that it’s cancelled. Check your connection, then '
      'try again.',
    );
    expect(app.event.status, EventStatus.live);
    expect(app.said, isNull);
  });

  test('no longer allowed is said even without a reload', () async {
    final app = _App();
    final actions = await app.open();
    app.api
      ..failures['cancel'] = forbidden
      ..failures['detail'] = lost;
    expect(await actions.run(_cancelAll, shown: _row(1)), isNull);
    expect(app.said, 'You can’t manage this event any more.');
  });

  test('an event that is gone is for its page to say', () async {
    final app = _App();
    final actions = await app.open();
    app.api
      ..failures['cancel'] = goneAway
      ..detailResult = null;
    expect(await actions.run(_cancelAll, shown: _row(1)), isNull);
    expect(app.said, isNull);
    expect(
      (app.container.read(app.page).error! as EventFailure).kind,
      FailureKind.gone,
    );
  });

  test('a reply made meanwhile stays, whichever is answered first', () async {
    final app = _App();
    final actions = await app.open();
    app.api.dateResult = _row(1);
    final held = app.api.hold('updateDate');
    final saved = actions.saveDate(_row(1), {'note': 'x'});
    app.container
        .read(eventChangesProvider.notifier)
        .add(
          const DateChanged(
            slug: 'swap',
            date: 'd1',
            attendingCount: 9,
            myReply: Reply.attending,
            replyKnown: true,
          ),
        );
    held.complete();
    await saved;
    expect(app.date('d1')!.attendingCount, 9);
    expect(app.date('d1')!.myReply, Reply.attending);
    expect(app.said, 'Your changes to Fri, Jan 8 are saved.');
  });

  test('a new viewer is told nothing, however late they come', () async {
    for (final method in ['cancelDate', 'detail']) {
      final app = _App();
      final actions = await app.open();
      final list = eventsListProvider(const EventFilters(), 'ben');
      app.api.actionResult = _event();
      final held = app.api.hold(method);
      // Its answer lacks the date, which is then looked up.
      final done = actions.run((
        act: HostAct.cancel,
        row: _row(66),
      ), shown: _row(66));
      await pumpEventQueue();
      app.signIn('ben');
      app.container.listen(list, (_, _) {});
      final changes = app.container.read(eventChangesProvider.notifier);
      final mark = changes.mark();
      held.complete();
      expect(await done, isNull);
      expect(changes.since(mark), isEmpty, reason: method);
      expect(app.said, isNull, reason: method);
    }
  });

  test('a date left without an answer is read for its viewer only', () async {
    for (final isNew in [false, true]) {
      final app = _App();
      final actions = await app.open();
      app.api.failures['updateDate'] = lost;
      await expectLater(
        actions.saveDate(_row(1), {'note': 'x'}),
        throwsA(isA<EventFailure>()),
      );
      final held = app.api.hold('detail');
      final left = actions.leaveDate('d1');
      // The page closes; the list still has to know.
      app.screen.close();
      if (isNew) app.signIn('ben');
      await pumpEventQueue();
      if (!isNew) app.changes.add(EventReplaced(_event()));
      final mark = app.changes.mark();
      held.complete();
      await left;
      // Once more for what crossed it.
      expect(app.api.callsTo('detail'), hasLength(isNew ? 1 : 2));
      expect(
        app.changes.since(mark).whereType<DateSaved>(),
        hasLength(isNew ? 0 : 1),
      );
      expect(app.changes.since(mark).isEmpty, isNew);
    }
  });

  test('a saved date has the list read again', () async {
    final app = _App();
    final actions = await app.open();
    app.container.listen(
      eventsListProvider(const EventFilters(), 'amy'),
      (_, _) {},
    );
    await pumpEventQueue();
    app.api
      ..calls.clear()
      ..dateResult = _row(1);
    await actions.saveDate(_row(1), {'start_time': '10:00'});
    await pumpEventQueue();
    expect(app.api.callsTo('list'), hasLength(1));
  });

  // The form was sent on a slow connection and left, and then the event was
  // cancelled; or two pages of it are open.
  group('an edit and a cancel that cross', () {
    EventDetail event({String title = 'Old', bool isOff = false}) =>
        aHostedEvent(
          title: title,
          status: isOff ? EventStatus.cancelled : EventStatus.live,
        );

    /// Sends both, and has [first] answered first. [last] is the event as the
    /// server then has it; null if it cannot be read.
    Future<(_App, EventFormModel)> cross(
      String first, {
      required EventDetail? last,
    }) async {
      final app = _App(event: event(), slug: formSlug);
      final actions = await app.open();
      app.container.listen(app.list, (_, _) {});
      await pumpEventQueue();
      app.api
        ..calls.clear()
        ..failures['list'] = lost
        ..actionResult = event(isOff: true)
        ..updateResult = event(title: 'New')
        ..detailResult = last;
      if (last == null) app.api.failures['detail'] = lost;
      final form = app.container
          .read(eventFormsProvider)
          .begin(
            viewer: 'amy',
            options: formOptions,
            start: fromEvent(event()),
            event: event(),
          );
      form.change('title', form.form.copyWith(title: 'New'));
      final holds = {
        for (final method in ['update', 'cancel']) method: app.api.hold(method),
      };
      final sent = form.send();
      final done = actions.run(_cancelAll, shown: null);
      await pumpEventQueue();
      app.changes
        ..add(PhotoSaved(slug: formSlug, url: 'new'))
        ..add(
          DateChanged(
            slug: formSlug,
            date: 'r1',
            attendingCount: 9,
            myReply: Reply.attending,
            replyKnown: true,
          ),
        );
      holds.remove(first)!.complete();
      await pumpEventQueue();
      expect(app.api.callsTo('detail'), isEmpty);
      holds.values.single.complete();
      await sent;
      expect(await done, isNull);
      expect(form.sent, isNotNull);
      return (app, form);
    }

    for (final first in ['update', 'cancel']) {
      test(
        'show what the server has, with the $first answered first',
        () async {
          final (app, _) = await cross(
            first,
            last: event(title: 'New', isOff: true).copyWith(coverUrl: 'new'),
          );
          expect(app.api.callsTo('detail'), hasLength(1));
          expect(app.event.status, EventStatus.cancelled);
          expect(app.event.title, 'New');
          expect(app.card.event.title, 'New');
          expect(app.card.cancelled, isTrue);
          expect(
            app.said,
            '${first == 'update' ? 'New' : 'Old'} is cancelled.',
          );
        },
      );
    }

    test('without a reread the last answer shows: the action', () async {
      final (app, _) = await cross('update', last: null);
      expect(app.said, 'Old is cancelled.');
      expect(app.event.status, EventStatus.cancelled);
      expect(app.event.title, 'Old');
      expect(app.card.cancelled, isTrue);
      expect(app.event.coverUrl, 'new');
      expect(app.date('r1')!.attendingCount, 9);
    });

    test('without a reread the last answer shows: the edit', () async {
      final (app, _) = await cross('cancel', last: null);
      expect(app.event.title, 'New');
      expect(app.event.status, EventStatus.live);
      expect(app.event.coverUrl, 'new');
      expect(app.date('r1')!.attendingCount, 9);
    });

    test('put back on meanwhile, it is said to be on', () async {
      final (app, _) = await cross('update', last: event(title: 'New'));
      expect(app.event.status, EventStatus.live);
      expect(app.said, 'New is back on.');
    });

    test('gone by then, it is for its page to say', () async {
      final app = _App();
      final actions = await app.open();
      app.api
        ..actionResult = _event(status: EventStatus.cancelled)
        ..detailResult = null;
      final held = app.api.hold('cancel');
      final done = actions.run(_cancelAll, shown: _row(1));
      app.changes.add(EventReplaced(_event()));
      held.complete();
      expect(await done, isNull);
      expect(app.said, isNull);
      expect(app.container.read(app.page).error, isA<EventFailure>());
    });

    test('a new viewer during the reread is told nothing', () async {
      final app = _App(event: event(), slug: formSlug);
      final actions = await app.open();
      app.api
        ..actionResult = event(isOff: true)
        ..updateResult = event(title: 'New');
      final form = app.container
          .read(eventFormsProvider)
          .begin(
            viewer: 'amy',
            options: formOptions,
            start: fromEvent(event()),
            event: event(),
          );
      form.change('title', form.form.copyWith(title: 'New'));
      final holds = [app.api.hold('update'), app.api.hold('cancel')];
      final reread = app.api.hold('detail');
      final sent = form.send();
      final done = actions.run(_cancelAll, shown: null);
      app.changes.add(EventReplaced(event()));
      for (final held in holds) {
        held.complete();
      }
      await pumpEventQueue();
      expect(app.api.callsTo('detail'), hasLength(2));
      app.signIn('ben');
      final mark = app.changes.mark();
      reread.complete();
      await sent;
      expect(await done, isNull);
      expect(app.changes.since(mark), isEmpty);
      expect(app.said, isNull);
    });

    test('and one more during the reread has it read again', () async {
      final app = _App();
      final actions = await app.open();
      app.api
        ..actionResult = _event(status: EventStatus.cancelled)
        ..detailResult = _event(status: EventStatus.cancelled);
      final held = app.api.hold('cancel');
      final reread = app.api.hold('detail');
      final done = actions.run(_cancelAll, shown: _row(1));
      app.changes.add(EventReplaced(_event()));
      held.complete();
      await pumpEventQueue();
      app.changes.add(EventReplaced(_event()));
      reread.complete();
      await done;
      expect(app.api.callsTo('detail'), hasLength(2));
      expect(app.event.status, EventStatus.cancelled);
    });
  });

  test('an answer that makes no sense is as good as none', () async {
    final app = _App();
    final actions = await app.open();
    app.api
      ..failures['cancel'] = lost
      ..failures['detail'] = const FormatException();
    expect(
      await actions.run(_cancelAll, shown: _row(1)),
      startsWith('We couldn’t confirm that it’s cancelled.'),
    );
  });

  test('whatever goes wrong, the sheet has something to say', () async {
    final app = _App();
    final actions = await app.open();
    app
      ..api.actionResult = _event()
      ..now = () => throw StateError('no clock');
    expect(
      await actions.run((act: HostAct.cancel, row: _row(66)), shown: null),
      'Something went wrong. Try again.',
    );
  });
}
