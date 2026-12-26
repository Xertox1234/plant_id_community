// The host's actions without a screen: what they ask for, and what the page
// and the list are told.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/providers/host_actions.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/event_errors.dart';
import 'package:plant_community_mobile/features/events/utils/event_rows.dart';
import 'package:plant_community_mobile/features/events/utils/events_clock.dart';
import 'package:plant_community_mobile/features/events/utils/viewer_zone.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';

import 'support/event_builders.dart';
import 'support/fake_events_api.dart';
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
  _App({EventDetail? event}) {
    addTearDown(container.dispose);
    api
      ..detailResult = event ?? _event()
      ..listResult = CursorPage(items: [aCard(1)]);
  }

  static final _viewer = NotifierProvider<_Viewer, String?>(_Viewer.new);

  final api = FakeEventsApi();
  late final container = ProviderContainer(
    overrides: [
      eventsApiProvider.overrideWithValue(api),
      forumViewerProvider.overrideWith((ref) => ref.watch(_viewer)),
      viewerZoneProvider.overrideWith((ref) async => 'America/Edmonton'),
      eventsClockProvider.overrideWithValue(() => DateTime.utc(2027, 1, 2)),
    ],
  );

  final page = eventDetailProvider('swap', 'amy');
  final provider = hostActionsProvider('swap', 'amy', 'page');

  void signIn(String viewer) => container.read(_viewer.notifier).set(viewer);

  Future<HostActions> open() async {
    container
      ..listen(page, (_, _) {})
      ..listen(provider, (_, _) {})
      ..listen(viewerZoneProvider, (_, _) {});
    await pumpEventQueue();
    api.calls.clear();
    return container.read(provider.notifier);
  }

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
}
