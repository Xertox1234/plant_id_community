import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/utils/event_errors.dart';
import 'package:plant_community_mobile/features/events/utils/host_text.dart';

import '../support/event_builders.dart';

const _weekly = EventRepeat(interval: 1, weekdays: [5], until: '2027-04-24');
const _staysUp = ' The page stays up, marked as cancelled.';

EventDetail _event({CancelScope? scope, EventRepeat? repeat = _weekly}) =>
    EventDetail(
      slug: 'riverside-market-a1b2c3',
      title: 'Riverside Farmers Market',
      category: testCategory,
      timezone: 'America/Edmonton',
      host: testHost,
      startDate: '2026-12-19',
      endDate: '2026-12-19',
      repeat: repeat,
      cancelScope: scope,
    );

void main() {
  group('cancelText', () {
    test('all_dates_with_the_count', () {
      expect(
        cancelText(_event(scope: (dates: 17, people: 46)), isHost: true),
        'All 17 upcoming dates are cancelled, and the 46 people attending are '
        'told by push and email.$_staysUp',
      );
    });

    test('a_single_event_goes_straight_to_the_people', () {
      String text(int people) => cancelText(
        _event(scope: (dates: 1, people: people), repeat: null),
        isHost: true,
      );
      expect(
        text(18),
        'The 18 people attending are told by push and email.$_staysUp',
      );
      expect(
        text(1),
        'The 1 person attending is told by push and email.$_staysUp',
      );
      expect(
        text(0),
        'Nobody else is attending yet, so there’s no one to tell.$_staysUp',
      );
    });

    test('words_two_dates_and_one_right', () {
      String text(int dates, int people) => cancelText(
        _event(scope: (dates: dates, people: people)),
        isHost: true,
      );
      expect(
        text(2, 1),
        'Both upcoming dates are cancelled, and the 1 person attending is told '
        'by push and email.$_staysUp',
      );
      expect(
        text(2, 0),
        'Both upcoming dates are cancelled. Nobody else is attending yet, so '
        'there’s no one to tell.$_staysUp',
      );
      expect(
        text(1, 5),
        'Its one upcoming date is cancelled, and the 5 people attending are '
        'told by push and email.$_staysUp',
      );
    });

    test('staff_get_no_number', () {
      expect(
        cancelText(_event(scope: (dates: 3, people: 29)), isHost: false),
        'All 3 upcoming dates are cancelled, and anyone attending is told by '
        'push and email.$_staysUp',
      );
      // The host is told that there is nobody. Staff may be in the number.
      expect(
        cancelText(
          _event(scope: (dates: 1, people: 0), repeat: null),
          isHost: false,
        ),
        'Anyone attending is told by push and email.$_staysUp',
      );
    });
  });

  test('cancelHint', () {
    String hint(int dates, int people, {bool isHost = true}) => cancelHint(
      _event(scope: (dates: dates, people: people)),
      isHost: isHost,
    );
    expect(hint(17, 46), 'All 17 upcoming dates, 46 people attending');
    expect(hint(2, 1), 'Both upcoming dates, 1 person attending');
    expect(hint(1, 29), 'Its one upcoming date, 29 people attending');
    expect(hint(3, 0), 'All 3 upcoming dates. Nobody else is attending yet.');
    expect(
      hint(3, 29, isHost: false),
      'All 3 upcoming dates. Anyone attending is told.',
    );
  });

  test('othersText', () {
    expect(
      othersText(_event(scope: (dates: 2, people: 0))),
      'The other dates stay on.',
    );
    expect(
      othersText(_event(scope: (dates: 1, people: 0))),
      'No other date is on.',
    );
    expect(othersText(_event()), 'No other date is on.');
  });

  group('outcomeText', () {
    EventDateRow row(int day, {bool off = false}) => EventDateRow(
      uuid: 'd$day',
      startsAt: DateTime.utc(2027, 1, day),
      endsAt: DateTime.utc(2027, 1, day, 1),
      localStart: '',
      localEnd: '',
      localDate: '',
      cancelled: off,
    );
    String text(
      HostAct act, {
      EventDateRow? date,
      EventStatus status = EventStatus.live,
      List<EventDateRow> upcoming = const [],
      int? count,
    }) => outcomeText(
      EventDetail(
        slug: 's',
        title: 'The market',
        category: const EventCategory(slug: 'market', name: 'Market'),
        timezone: 'America/Edmonton',
        host: const MemberCard(username: 'amy'),
        status: status,
        startDate: '',
        endDate: '',
        nextDate: upcoming.where((row) => !row.cancelled).firstOrNull,
        upcomingDates: upcoming,
        upcomingDatesCount: count ?? upcoming.length,
      ),
      act,
      date,
      dayOf: (row) => row.uuid,
    );

    test('names what was cancelled', () {
      expect(text(HostAct.cancel, date: row(1)), 'd1 is cancelled.');
      expect(text(HostAct.cancel), 'The market is cancelled.');
      // Staff cancelled all of it meanwhile.
      expect(
        text(HostAct.cancel, date: row(1), status: EventStatus.cancelled),
        'The market is cancelled.',
      );
    });

    test('says which dates stay off', () {
      const back = 'The market is back on.';
      expect(text(HostAct.restore, date: row(1)), 'd1 is back on.');
      expect(text(HostAct.restore, upcoming: [row(1)]), back);
      expect(
        text(HostAct.restore, upcoming: [row(1), row(2, off: true)]),
        '$back Dates cancelled on their own are still off.',
      );
      expect(
        text(HostAct.restore, upcoming: [row(1)], count: 2),
        '$back Any dates cancelled on their own stay off.',
      );
      expect(
        text(HostAct.restore, upcoming: [row(1, off: true)]),
        '$back Its dates were cancelled on their own, so none is on yet.',
      );
    });
  });
}
