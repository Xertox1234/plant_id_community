import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/utils/event_dates.dart';
import 'package:timezone/timezone.dart' as tz;

EventSummary event({
  String city = 'Calgary',
  String region = 'AB',
  String timezone = 'America/Edmonton',
  bool isOnline = false,
  bool allDay = false,
}) => EventSummary(
  slug: 'riverside-market-a1b2c3',
  title: 'Riverside Farmers Market',
  category: const EventCategory(slug: 'farmers-market', name: 'Farmers market'),
  venueName: 'Riverside Hall',
  city: city,
  region: region,
  country: 'CA',
  isOnline: isOnline,
  timezone: timezone,
  allDay: allDay,
  host: const MemberCard(username: 'riverside_market'),
);

DateCard row(
  EventSummary ev, {
  String startsAt = '2026-12-26T15:00:00Z',
  String endsAt = '2026-12-26T21:00:00Z',
  String localStart = '2026-12-26T09:00',
  String localEnd = '2026-12-26T15:00',
  bool cancelled = false,
}) => DateCard(
  uuid: '11111111-1111-1111-1111-111111111111',
  startsAt: DateTime.parse(startsAt),
  endsAt: DateTime.parse(endsAt),
  localStart: localStart,
  localEnd: localEnd,
  localDate: localStart.substring(0, 10),
  cancelled: cancelled,
  event: ev,
);

final now = DateTime.parse('2026-12-24T18:00:00Z');

// 9 AM at UTC-6, all year since Alberta stopped changing its clocks.
final market = row(event());

final talk = row(
  event(isOnline: true, city: '', region: ''),
  startsAt: '2026-12-29T02:00:00Z',
  endsAt: '2026-12-29T03:00:00Z',
  localStart: '2026-12-28T20:00',
  localEnd: '2026-12-28T21:00',
);

// Dec 18 to Jan 3, all day: the end is midnight after the last day.
final sale = row(
  event(allDay: true),
  startsAt: '2026-12-18T06:00:00Z',
  endsAt: '2027-01-04T06:00:00Z',
  localStart: '2026-12-18T00:00',
  localEnd: '2027-01-04T00:00',
);

final party = row(
  event(),
  startsAt: '2026-12-27T03:00:00Z',
  endsAt: '2026-12-27T08:00:00Z',
  localStart: '2026-12-26T21:00',
  localEnd: '2026-12-27T02:00',
);

DateTime at(String iso) => DateTime.parse(iso);

String time(DateCard r, String? zone) => timeText(r, r.event, viewerZone: zone);
String card(DateCard r, String? zone, [DateTime? when]) =>
    cardTime(r, r.event, now: when ?? now, viewerZone: zone);
String note(EventSummary ev, String? zone, DateCard r) =>
    zoneNote(ev, r, viewerZone: zone);

/// The browser's "Etc/Unknown" and a phone that would not say.
const noZone = [null, 'Etc/Unknown'];

void main() {
  group('in-person events', () {
    for (final zone in [
      'Asia/Tokyo',
      'America/Edmonton',
      'Pacific/Honolulu',
      'UTC',
    ]) {
      test("keep the event's own time and day on a phone in $zone", () {
        expect(time(market, zone), '9:00 AM to 3:00 PM');
        expect(card(market, zone), '9:00 AM');
        final key = dayKey(market, viewerZone: zone);
        expect(key, '2026-12-26');
        expect(dayHeading(key, now: now), (
          date: 'Dec 26',
          weekday: 'Saturday',
        ));
      });
    }

    test('a_calgary_market_reads_nine_in_any_phone_zone', () {
      final dates = [
        row(
          event(),
          startsAt: '2027-01-09T15:00:00Z',
          endsAt: '2027-01-09T21:00:00Z',
          localStart: '2027-01-09T09:00',
          localEnd: '2027-01-09T15:00',
        ),
        row(
          event(),
          startsAt: '2027-07-10T15:00:00Z',
          endsAt: '2027-07-10T21:00:00Z',
          localStart: '2027-07-10T09:00',
          localEnd: '2027-07-10T15:00',
        ),
      ];
      for (final zone in ['America/Toronto', 'Europe/London']) {
        for (final date in dates) {
          expect(time(date, zone), '9:00 AM to 3:00 PM', reason: zone);
          expect(note(date.event, zone, date), 'Calgary time', reason: zone);
        }
      }
    });

    test("read as the API's strings, never worked out from the instants", () {
      // An instant no zone data puts at 9 AM in Edmonton.
      final odd = row(event(), startsAt: '2026-12-26T12:00:00Z');
      for (final zone in ['America/Edmonton', 'Asia/Tokyo', null]) {
        expect(time(odd, zone), '9:00 AM to 3:00 PM', reason: '$zone');
        expect(card(odd, zone), '9:00 AM', reason: '$zone');
        expect(dayKey(odd, viewerZone: zone), '2026-12-26', reason: '$zone');
      }
    });

    test('writes noon and midnight as 12', () {
      final late = row(
        event(),
        localStart: '2026-12-26T12:00',
        localEnd: '2026-12-27T00:05',
      );
      expect(time(late, null), '12:00 PM to 12:05 AM');
    });
  });

  group('online events', () {
    test("read in the viewer's zone, on the viewer's day", () {
      expect(time(talk, 'America/Toronto'), '9:00 PM to 10:00 PM');
      expect(card(talk, 'America/Toronto'), '9:00 PM your time');
      expect(dayKey(talk, viewerZone: 'America/Toronto'), '2026-12-28');

      expect(card(talk, 'Asia/Tokyo'), '11:00 AM your time');
      expect(dayKey(talk, viewerZone: 'Asia/Tokyo'), '2026-12-29');
    });

    test("in the event's own zone read as the API sent them, whatever the "
        "phone's zone data says", () {
      final stale = row(
        talk.event,
        startsAt: '2026-12-29T02:00:00Z',
        endsAt: '2026-12-29T03:00:00Z',
        localStart: '2026-12-28T20:30',
        localEnd: '2026-12-28T21:00',
      );
      expect(card(stale, 'America/Edmonton'), '8:30 PM your time');
    });

    test("an all-day one keeps the event's days", () {
      final ev = event(isOnline: true, allDay: true);
      final online = row(
        ev,
        startsAt: '2026-12-18T06:00:00Z',
        endsAt: '2027-01-04T06:00:00Z',
        localStart: '2026-12-18T00:00',
        localEnd: '2027-01-04T00:00',
      );
      expect(dayKey(online, viewerZone: 'Asia/Tokyo'), '2026-12-18');
      expect(time(online, 'Asia/Tokyo'), 'All day');
      expect(card(online, 'Asia/Tokyo'), 'Until Jan 3');
    });
  });

  group('dates that end on a later day', () {
    test('an all-day range under way reads until its last day', () {
      expect(card(sale, 'Pacific/Honolulu'), 'Until Jan 3');
      expect(time(sale, 'Pacific/Honolulu'), 'All day');
    });

    test('before it starts and once it is over it reads All day', () {
      expect(card(sale, null, at('2026-12-10T12:00:00Z')), 'All day');
      expect(card(sale, null, at('2027-01-05T12:00:00Z')), 'All day');
    });

    test('a date over midnight gives both times, without a day', () {
      expect(time(party, null), '9:00 PM to 2:00 AM');
      expect(dayKey(party, viewerZone: null), '2026-12-26');
    });

    test('a timed date longer than a day says which day it ends', () {
      final fair = row(
        event(),
        localEnd: '2026-12-28T17:00',
        endsAt: '2026-12-28T23:00:00Z',
      );
      expect(time(fair, null), '9:00 AM to Dec 28, 5:00 PM');
      expect(card(fair, null, at('2026-12-27T12:00:00Z')), 'Until Dec 28');
    });
  });

  group('isHappeningNow', () {
    test('is for a date over several days, from its start up to its end', () {
      bool on(String iso) => isHappeningNow(sale, now: at(iso));
      expect(on('2026-12-18T05:59:59Z'), isFalse);
      expect(on('2026-12-18T06:00:00Z'), isTrue);
      expect(on('2027-01-04T05:59:59Z'), isTrue);
      expect(on('2027-01-04T06:00:00Z'), isFalse);
    });

    test('leaves a date of one day, or one night, under its own day', () {
      final noon = at('2026-12-26T18:00:00Z');
      expect(isHappeningNow(market, now: noon), isFalse);
      expect(card(market, null, noon), '9:00 AM');
      expect(isHappeningNow(party, now: at('2026-12-27T04:00:00Z')), isFalse);
      final oneDay = row(
        sale.event,
        startsAt: '2026-12-18T06:00:00Z',
        endsAt: '2026-12-19T06:00:00Z',
        localStart: '2026-12-18T00:00',
        localEnd: '2026-12-19T00:00',
      );
      expect(isHappeningNow(oneDay, now: at('2026-12-18T12:00:00Z')), isFalse);
    });

    test('is never a cancelled date', () {
      final off = sale.copyWith(cancelled: true);
      expect(isHappeningNow(off, now: now), isFalse);
      expect(card(off, null), 'All day');
    });
  });

  group('dayHeading', () {
    test('names the day itself', () {
      expect(dayHeading('2026-01-01', now: now), (
        date: 'Jan 1',
        weekday: 'Thursday',
      ));
    });

    test('shows a different year', () {
      expect(dayHeading('2027-01-02', now: now), (
        date: 'Jan 2, 2027',
        weekday: 'Saturday',
      ));
      expect(dayHeading('2025-12-27', now: now).date, 'Dec 27, 2025');
    });
  });

  group('zoneNote', () {
    test("names the event's city when the viewer's clock differs", () {
      expect(note(market.event, 'Asia/Tokyo', market), 'Calgary time');
    });

    test('is empty when both zones read the same at that moment', () {
      expect(note(market.event, 'America/Chicago', market), '');
      // In July, Chicago is an hour ahead of 9 AM at UTC-6.
      final july = row(
        event(),
        startsAt: '2027-07-10T15:00:00Z',
        localStart: '2027-07-10T09:00',
      );
      expect(note(july.event, 'America/Chicago', july), 'Calgary time');
    });

    test("is empty in the event's own zone, whatever the phone's zone data "
        'says', () {
      expect(note(market.event, 'America/Edmonton', market), '');
    });

    test("says an online time is the viewer's when the zones differ", () {
      expect(note(talk.event, 'Asia/Tokyo', talk), 'your time');
      expect(note(talk.event, 'America/Edmonton', talk), '');
    });

    test('is empty for an all-day event', () {
      expect(note(sale.event, 'Asia/Tokyo', sale), '');
    });

    // local_start and starts_at put both events an hour ahead of the viewer.
    final vancouver = row(
      event(city: 'Vancouver', region: 'BC', timezone: 'America/Vancouver'),
      startsAt: '2026-12-26T16:00:00Z',
      localStart: '2026-12-26T09:00',
    );

    test('names the city, not a zone the viewer would take for their own', () {
      expect(note(market.event, 'America/Denver', market), 'Calgary time');
      expect(
        note(vancouver.event, 'America/Los_Angeles', vancouver),
        'Vancouver time',
      );
    });

    test('does without a city', () {
      expect(
        note(event(city: ''), 'America/Denver', market),
        'local time there',
      );
    });

    test("names the city when the phone does not know the event's zone", () {
      final ev = event(timezone: 'posixrules');
      expect(note(ev, 'Asia/Tokyo', market), 'Calgary time');
      for (final zone in noZone) {
        expect(note(ev, zone, market), 'Calgary time', reason: '$zone');
      }
      expect(
        note(event(timezone: 'posixrules', city: ''), 'Asia/Tokyo', market),
        'local time there',
      );
      // The clocks can still be compared.
      expect(note(ev, 'America/Chicago', market), '');
    });

    test("names the city, or an online event's zone, when the viewer's is "
        'unknown', () {
      for (final zone in noZone) {
        expect(note(market.event, zone, market), 'Calgary time');
        expect(note(talk.event, zone, talk), 'Mountain Time');
      }
    });

    test('names each zone the form offers as the website does', () {
      // A zone the list has no name for falls back to the place.
      String zoneName(String zone) =>
          note(event(isOnline: true, city: '', timezone: zone), null, talk);
      expect(zoneName('America/Toronto'), 'Eastern Time');
      expect(zoneName('America/Regina'), 'Central Standard Time');
      expect(zoneName('America/Phoenix'), 'Mountain Standard Time');
      expect(zoneName('Europe/London'), 'local time there');
    });
  });

  group('an online event on a phone with no known zone', () {
    test("an_unknown_phone_zone_shows_the_events_own_time", () {
      for (final zone in noZone) {
        expect(time(talk, zone), '8:00 PM to 9:00 PM');
        expect(card(talk, zone), '8:00 PM Mountain Time');
        expect(dayKey(talk, viewerZone: zone), '2026-12-28');
      }
    });

    test('still tells whether it is happening now', () {
      final long = row(
        talk.event,
        startsAt: '2026-12-29T02:00:00Z',
        endsAt: '2026-12-31T03:00:00Z',
        localStart: '2026-12-28T20:00',
        localEnd: '2026-12-30T21:00',
      );
      final during = at('2026-12-30T00:00:00Z');
      expect(isHappeningNow(long, now: during), isTrue);
      expect(card(long, null, during), 'Until Dec 30');
    });

    test("does not throw when the event's zone is unknown too", () {
      final ev = event(
        isOnline: true,
        city: '',
        region: '',
        timezone: 'posixrules',
      );
      for (final zone in noZone) {
        expect(
          cardTime(talk, ev, now: now, viewerZone: zone),
          '8:00 PM local time there',
        );
      }
    });
  });

  group('an event page', () {
    String day(DateCard r, DayStyle style, {DateTime? when, String? zone}) =>
        dayText(r, r.event, style, now: when ?? now, viewerZone: zone);

    test('names the day in full, with the year when it is another', () {
      expect(day(market, DayStyle.long), 'Saturday, December 26');
      expect(day(market, DayStyle.short), 'Sat, Dec 26');
      final later = at('2027-02-01T18:00:00Z');
      expect(
        day(market, DayStyle.long, when: later),
        'Saturday, December 26, 2026',
      );
      expect(day(market, DayStyle.short, when: later), 'Sat, Dec 26, 2026');
    });

    test('runs an all-day event to its last day, not the midnight after', () {
      expect(
        day(sale, DayStyle.long),
        'Friday, December 18 to Sunday, January 3, 2027',
      );
      expect(day(sale, DayStyle.short), 'Fri, Dec 18 to Sun, Jan 3, 2027');
      final oneDay = row(
        sale.event,
        localStart: '2026-12-18T00:00',
        localEnd: '2026-12-19T00:00',
      );
      expect(day(oneDay, DayStyle.long), 'Friday, December 18');
    });

    test('gives an online event the viewer’s day', () {
      expect(
        day(talk, DayStyle.long, zone: 'Europe/London'),
        'Tuesday, December 29',
      );
      expect(dayTile(talk, talk.event, viewerZone: 'Europe/London'), (
        month: 'Dec',
        day: '29',
      ));
    });

    test('says whose time it is only when that is not plain', () {
      String both(DateCard r, String zone) =>
          timeWithZone(r, r.event, viewerZone: zone);
      expect(
        both(market, 'America/Vancouver'),
        '9:00 AM to 3:00 PM Calgary time',
      );
      expect(both(market, 'America/Edmonton'), '9:00 AM to 3:00 PM');
      expect(both(sale, 'America/Edmonton'), 'All day');
    });
  });

  group('the bundled zone data', () {
    test('has Alberta at UTC-6 in winter and summer', () {
      time(talk, 'Asia/Tokyo'); // Loads the zone data if nothing has.
      final edmonton = tz.getLocation('America/Edmonton');
      for (final month in [1, 7]) {
        final there = tz.TZDateTime.from(
          DateTime.utc(2027, month, 9),
          edmonton,
        );
        expect(
          there.timeZoneOffset,
          const Duration(hours: -6),
          reason: '$month',
        );
      }
    });

    test(
      'a phone in Alberta reads a January online event at the right time',
      () {
        // 10 AM in Toronto (UTC-5) is 9 AM in Edmonton.
        final online = row(
          event(isOnline: true, city: '', timezone: 'America/Toronto'),
          startsAt: '2027-01-09T15:00:00Z',
          endsAt: '2027-01-09T16:00:00Z',
          localStart: '2027-01-09T10:00',
          localEnd: '2027-01-09T11:00',
        );
        expect(time(online, 'America/Edmonton'), '9:00 AM to 10:00 AM');
        expect(card(online, 'America/Edmonton'), '9:00 AM your time');
        expect(note(online.event, 'America/Edmonton', online), 'your time');
      },
    );

    test(
      'a phone in Alberta is told whose time a January event elsewhere is',
      () {
        // Regina is on the same clock all year; Denver is an hour behind.
        final regina = row(
          event(city: 'Regina', region: 'SK', timezone: 'America/Regina'),
          startsAt: '2027-01-09T15:00:00Z',
          endsAt: '2027-01-09T16:00:00Z',
          localStart: '2027-01-09T09:00',
          localEnd: '2027-01-09T10:00',
        );
        final denver = row(
          event(city: 'Denver', region: 'CO', timezone: 'America/Denver'),
          startsAt: '2027-01-09T16:00:00Z',
          endsAt: '2027-01-09T17:00:00Z',
          localStart: '2027-01-09T09:00',
          localEnd: '2027-01-09T10:00',
        );
        expect(note(regina.event, 'America/Edmonton', regina), '');
        expect(note(denver.event, 'America/Edmonton', denver), 'Denver time');
      },
    );
  });

  test("leaves the phone's local zone as the care reminders set it", () {
    time(talk, 'Asia/Tokyo'); // Loads the zone data if nothing has.
    tz.setLocalLocation(tz.getLocation('America/Halifax'));
    time(talk, 'Europe/London');
    expect(tz.local.name, 'America/Halifax');
  });
}
