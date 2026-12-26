import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/utils/event_rows.dart';

EventDateRow row(int day, {Reply? myReply}) {
  final start = DateTime.utc(2027, 1, day);
  return EventDateRow(
    uuid: 'd$day',
    startsAt: start,
    endsAt: start.add(const Duration(hours: 1)),
    localStart: '',
    localEnd: '',
    localDate: '',
    myReply: myReply,
  );
}

EventDetail event({
  EventStatus status = EventStatus.live,
  EventDateRow? nextDate,
  List<EventDateRow> upcoming = const [],
  int? count,
  List<EventDateRow> past = const [],
}) => EventDetail(
  slug: 'riverside-market-a1b2c3',
  title: 'Riverside Farmers Market',
  category: const EventCategory(slug: 'farmers-market', name: 'Farmers market'),
  timezone: 'America/Edmonton',
  host: const MemberCard(username: 'riverside_market'),
  status: status,
  startDate: '2027-01-01',
  endDate: '2027-01-01',
  nextDate: nextDate,
  upcomingDates: List.unmodifiable(upcoming),
  upcomingDatesCount: count ?? upcoming.length,
  pastDates: List.unmodifiable(past),
);

List<String> ids(List<EventDateRow> rows) => [for (final r in rows) r.uuid];

void main() {
  final past = [row(2), row(1)];

  group('findDate', () {
    final all = event(nextDate: row(3), upcoming: [row(4)], past: past);

    test('looks in the next, upcoming and past dates', () {
      for (final id in ['d3', 'd4', 'd1']) {
        expect(findDate(all, id)?.uuid, id);
      }
    });

    test('finds nothing for an unknown date, or none', () {
      expect(findDate(all, 'd9'), isNull);
      expect(findDate(all, null), isNull);
    });
  });

  group('shownDate', () {
    test('opens a cancelled event on its first date to come', () {
      final off = event(
        status: EventStatus.cancelled,
        upcoming: [row(8), row(9)],
        past: past,
      );
      expect(shownDate(off, null)?.uuid, 'd8');
      expect(shownDate(off, 'd1')?.uuid, 'd1');
    });

    test(
      'opens a cancelled event with none to come on its newest past date',
      () {
        final off = event(status: EventStatus.cancelled, past: past);
        expect(shownDate(off, null)?.uuid, 'd2');
      },
    );

    test('opens a live event on its next date, else its newest past one', () {
      final on = event(nextDate: row(8), past: past);
      expect(shownDate(on, null)?.uuid, 'd8');
      expect(shownDate(event(past: past), null)?.uuid, 'd2');
      expect(shownDate(event(), null), isNull);
    });
  });

  test('patchDate changes every copy of the date and no other', () {
    final before = event(
      nextDate: row(3),
      upcoming: [row(3), row(4)],
      past: past,
    );
    final after = patchDate(before, 'd3', (r) => r.copyWith(note: 'Moved'));
    expect(after.nextDate?.note, 'Moved');
    expect(after.upcomingDates.map((r) => r.note), ['Moved', '']);
    expect(after.pastDates.map((r) => r.note), ['', '']);
    expect(before.nextDate?.note, '');
    expect(patchDate(event(), 'd3', (r) => r).nextDate, isNull);
  });

  test('withDate puts a date in its place', () {
    final before = event(upcoming: [row(3), row(5)], past: past);
    expect(ids(withDate(before, row(4), over: false).upcomingDates), [
      'd3',
      'd4',
      'd5',
    ]);
    expect(ids(withDate(before, row(4), over: true).pastDates), [
      'd2',
      'd1',
      'd4',
    ]);
  });

  group('withLaterDates', () {
    final prev = event(upcoming: [row(3), row(5), row(9)], count: 90);

    test('keeps the dates loaded past those the fresh event lists', () {
      final fresh = event(upcoming: [row(3), row(4)], count: 90);
      expect(ids(withLaterDates(fresh, prev, null).upcomingDates), [
        'd3',
        'd4',
        'd5',
        'd9',
      ]);
    });

    test('drops the date asked for when the fresh event lacks it', () {
      final fresh = event(upcoming: [row(3), row(4)], count: 90);
      expect(ids(withLaterDates(fresh, prev, 'd9').upcomingDates), [
        'd3',
        'd4',
        'd5',
      ]);
    });

    test('counts from the 60th date, not one that follows after a gap', () {
      DateTime start(int n) => DateTime.utc(2027, 1, n);
      EventDateRow named(String id, int n) => EventDateRow(
        uuid: id,
        startsAt: start(n),
        endsAt: start(n),
        localStart: '',
        localEnd: '',
        localDate: '',
      );
      // Sixty listed, then the one asked for, far off.
      final listed = [for (var n = 1; n <= 60; n++) named('n$n', n)];
      final fresh = event(upcoming: [...listed, named('far', 200)], count: 90);
      final loaded = event(upcoming: [...listed, named('n61', 61)], count: 90);
      expect(
        ids(withLaterDates(fresh, loaded, 'far').upcomingDates).sublist(59),
        ['n60', 'n61', 'far'],
      );
    });

    test('keeps none from before the schedule changed', () {
      EventDetail at({
        bool allDay = false,
        String startDate = '2027-01-01',
        String startTime = '09:00',
        String endDate = '2027-01-01',
        String endTime = '15:00',
        String timezone = 'America/Edmonton',
        EventRepeat? repeat = const EventRepeat(
          interval: 1,
          weekdays: [0, 5],
          until: '2028-01-01',
        ),
        String title = 'Market',
        List<EventDateRow>? upcoming,
      }) => EventDetail(
        slug: 'market',
        title: title,
        category: const EventCategory(slug: 'market', name: 'Market'),
        timezone: timezone,
        host: const MemberCard(username: 'amy'),
        allDay: allDay,
        startDate: startDate,
        startTime: startTime,
        endDate: endDate,
        endTime: endTime,
        repeat: repeat,
        upcomingDates: upcoming ?? [row(3)],
        upcomingDatesCount: 90,
      );
      final loaded = at(upcoming: [row(3), row(9)]);
      // Not `const`: the server's repeat is never the same object.
      final again = EventRepeat(
        interval: 1,
        weekdays: [0, 5],
        until: '2028-01-01',
      );
      expect(
        ids(
          withLaterDates(
            at(title: 'New', repeat: again),
            loaded,
            null,
          ).upcomingDates,
        ),
        ['d3', 'd9'],
      );
      EventRepeat every({
        int interval = 1,
        List<int> weekdays = const [0, 5],
        String until = '2028-01-01',
      }) => EventRepeat(interval: interval, weekdays: weekdays, until: until);
      for (final (what, fresh) in [
        ('all day', at(allDay: true)),
        ('start date', at(startDate: '2027-01-02')),
        ('start time', at(startTime: '10:00')),
        ('end date', at(endDate: '2027-01-02')),
        ('end time', at(endTime: '16:00')),
        ('zone', at(timezone: 'America/Vancouver')),
        ('no repeat', at(repeat: null)),
        ('interval', at(repeat: every(interval: 2))),
        ('weekdays', at(repeat: every(weekdays: [5]))),
        ('until', at(repeat: every(until: '2028-02-01'))),
      ]) {
        final merged = withLaterDates(fresh, loaded, null);
        expect(merged, same(fresh), reason: what);
        expect(merged.upcomingDatesCount, 90);
      }
    });

    test('leaves an event that lists all its dates alone', () {
      final fresh = event(upcoming: [row(3)]);
      expect(withLaterDates(fresh, prev, null), same(fresh));
      final empty = event(count: 2);
      expect(withLaterDates(empty, prev, null), same(empty));
    });
  });

  test('addAllDates fills the gap before a far date, in order and once each, '
      'keeping newer rows', () {
    final mine = row(1, myReply: Reply.attending);
    final loaded = event(upcoming: [mine, row(5)], count: 5);
    final all = addAllDates(loaded, [
      for (final day in [1, 2, 3, 4, 5]) row(day),
    ]);
    expect(ids(all.upcomingDates), ['d1', 'd2', 'd3', 'd4', 'd5']);
    expect(all.upcomingDates.first, same(mine));
    expect(all.upcomingDatesCount, 5);
  });

  test('addAllDates leaves past dates among the past', () {
    final all = addAllDates(event(past: past), [row(2), row(3)]);
    expect(ids(all.upcomingDates), ['d3']);
  });

  test(
    'placeText names the venue, city and region, as far as they are known',
    () {
      EventSummary place(String venue, String city, String region) =>
          EventSummary(
            slug: 's',
            title: 't',
            category: const EventCategory(slug: 'c', name: 'C'),
            timezone: 'UTC',
            host: const MemberCard(username: 'u'),
            venueName: venue,
            city: city,
            region: region,
          );
      expect(
        placeText(place('Station Hall', 'Calgary', 'AB')),
        'Station Hall, Calgary, AB',
      );
      expect(placeText(place('', 'Calgary', '')), 'Calgary');
      expect(placeText(place('', '', '')), '');
    },
  );

  group('withKeptDates', () {
    test('keeps the past dates loaded, newest first', () {
      final fresh = event(past: [row(9), row(8)]);
      final prev = event(past: [row(8), row(3)]);
      expect(ids(withKeptDates(fresh, prev, null).pastDates), [
        'd9',
        'd8',
        'd3',
      ]);
    });

    test('drops the date asked for when the answer lacks it', () {
      final prev = event(past: [row(3)]);
      expect(withKeptDates(event(), prev, 'd3').pastDates, isEmpty);
    });

    test('moves a date that is over by now', () {
      final fresh = event(past: [row(3)]);
      final kept = withKeptDates(fresh, event(upcoming: [row(3)]), null);
      expect(ids(kept.pastDates), ['d3']);
      expect(kept.upcomingDates, isEmpty);
    });
  });

  test('withLaterDates keeps none from before the event went off or on', () {
    final rows = [row(1), row(2)];
    final prev = event(upcoming: [...rows, row(9)], count: 3);
    final live = event(upcoming: rows, count: 3);
    final off = event(status: EventStatus.cancelled, upcoming: rows, count: 3);
    expect(ids(withLaterDates(live, prev, null).upcomingDates), [
      'd1',
      'd2',
      'd9',
    ]);
    expect(ids(withLaterDates(off, prev, null).upcomingDates), ['d1', 'd2']);
  });

  test('isOver goes by the clock too', () {
    final open = event(upcoming: [row(3)]);
    expect(isOver(open, row(3), DateTime.utc(2027, 1, 3)), isFalse);
    expect(isOver(open, row(3), DateTime.utc(2027, 1, 3, 1)), isTrue);
    expect(isOver(event(past: past), row(2), DateTime.utc(2026)), isTrue);
  });

  group('withoutDate', () {
    test('goes on to the next date that is on', () {
      final off = row(4).copyWith(cancelled: true);
      final before = event(
        nextDate: row(3),
        upcoming: [row(3), off, row(5)],
        count: 70,
      );
      final after = withoutDate(before, 'd3');
      expect(after.nextDate?.uuid, 'd5');
      expect(ids(after.upcomingDates), ['d4', 'd5']);
      expect(after.upcomingDatesCount, 69);
      expect(withoutDate(event(nextDate: row(3)), 'd3').nextDate, isNull);
    });

    test('leaves the count alone for a past date, or an unknown one', () {
      final before = event(nextDate: row(3), upcoming: [row(3)], past: past);
      expect(ids(withoutDate(before, 'd1').pastDates), ['d2']);
      expect(withoutDate(before, 'd1').upcomingDatesCount, 1);
      expect(withoutDate(before, 'd9').nextDate?.uuid, 'd3');
    });
  });
}
