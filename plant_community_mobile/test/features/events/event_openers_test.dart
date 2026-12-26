import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/services/event_openers.dart';

import 'support/event_builders.dart';

const _link = 'https://houseplant-md.com/events/swap-ab12cd?date=2026-12-26';

final _saturday = aMockDate(
  '2026-12-26',
  start: '2026-12-26T09:00',
  end: '2026-12-26T15:00',
);

void main() {
  group('CalendarEntry', () {
    test('an in-person event in Calgary', () {
      final entry = CalendarEntry.of(aMockEvent(), _saturday);
      expect(entry.title, 'Riverside Farmers Market');
      expect(entry.startsAt, DateTime.utc(2026, 12, 26, 15));
      expect(entry.endsAt, DateTime.utc(2026, 12, 26, 21));
      expect(entry.timezone, 'America/Edmonton');
      expect(entry.days, isNull);
      expect(
        entry.place,
        'Riverside Community Hall, 1180 Bow Trail, Calgary, AB',
      );
      expect(entry.description, aMockEvent().description);
      expect(entry.link.toString(), _link);
    });

    test('the hours are the instants, whatever the local text says', () {
      final row = EventDateRow(
        uuid: 'd1',
        startsAt: DateTime.utc(2026, 12, 26, 15),
        endsAt: DateTime.utc(2026, 12, 26, 21),
        localStart: '1999-01-01T01:00',
        localEnd: '1999-01-01T02:00',
        localDate: '1999-01-01',
      );
      final entry = CalendarEntry.of(aMockEvent(), row);
      expect(entry.startsAt, row.startsAt);
      expect(entry.endsAt, row.endsAt);
    });

    test('a place leaves out what is not known', () {
      final entry = CalendarEntry.of(aMockEvent(venue: ''), _saturday);
      expect(entry.place, '1180 Bow Trail, Calgary, AB');
    });

    test('an online event is at its join link', () {
      const join = 'https://meet.example.com/fern';
      final event = aMockEvent(online: true, onlineUrl: join);
      expect(CalendarEntry.of(event, _saturday).place, join);
      expect(CalendarEntry.of(aMockEvent(online: true), _saturday).place, '');
    });

    test('the host’s note follows the description', () {
      final row = _saturday.copyWith(note: 'Indoors today');
      expect(
        CalendarEntry.of(aMockEvent(description: 'Growers.'), row).description,
        'Growers.\n\nIndoors today',
      );
      expect(
        CalendarEntry.of(aMockEvent(description: ''), row).description,
        'Indoors today',
      );
    });

    test('an all-day event is its days, the last one included', () {
      final row = aMockDate(
        'd1',
        start: '2026-12-18T00:00',
        end: '2027-01-04T00:00',
      );
      expect(CalendarEntry.of(aMockEvent(allDay: true), row).days, (
        first: DateTime.utc(2026, 12, 18),
        last: DateTime.utc(2027, 1, 3),
      ));
    });
  });

  group('toCalendarEvent', () {
    const iPhone = TargetPlatform.iOS;
    const android = TargetPlatform.android;

    for (final platform in [iPhone, android]) {
      test('has the instants and the zone on ${platform.name}', () {
        final event = toCalendarEvent(
          CalendarEntry.of(aMockEvent(), _saturday),
          platform,
        );
        expect(event.title, 'Riverside Farmers Market');
        expect(event.startDate, DateTime.utc(2026, 12, 26, 15));
        expect(event.endDate, DateTime.utc(2026, 12, 26, 21));
        expect(event.timeZone, 'America/Edmonton');
        expect(event.allDay, isFalse);
        expect(
          event.location,
          'Riverside Community Hall, 1180 Bow Trail, Calgary, AB',
        );
        expect(event.recurrence, isNull);
        expect(event.androidParams.emailInvites, isNull);
      });
    }

    test('an iPhone has a field for the link', () {
      final event = toCalendarEvent(
        CalendarEntry.of(aMockEvent(description: 'Growers.'), _saturday),
        iPhone,
      );
      expect(event.iosParams.url, _link);
      expect(event.description, 'Growers.');
    });

    test('Android has the link in the description', () {
      final entry = CalendarEntry.of(
        aMockEvent(description: 'Growers.'),
        _saturday,
      );
      expect(toCalendarEvent(entry, android).description, 'Growers.\n\n$_link');
    });

    test('nothing to say is nothing sent', () {
      final entry = CalendarEntry.of(
        aMockEvent(online: true, description: ''),
        _saturday,
      );
      expect(toCalendarEvent(entry, iPhone).description, isNull);
      expect(toCalendarEvent(entry, iPhone).location, isNull);
      expect(toCalendarEvent(entry, android).description, _link);
    });

    test('an all-day date that kept its hours is its own day', () {
      final entry = CalendarEntry.of(
        aMockEvent(allDay: true),
        aMockDate('d1', start: '2026-12-26T17:00', end: '2026-12-26T19:00'),
      );
      final day = DateTime.utc(2026, 12, 26);
      expect(entry.days, (first: day, last: day));

      final onAndroid = toCalendarEvent(entry, android);
      expect(onAndroid.allDay, isTrue);
      expect(onAndroid.timeZone, 'UTC');
      expect(onAndroid.startDate, day);
      expect(onAndroid.endDate, DateTime.utc(2026, 12, 27));

      final onIPhone = toCalendarEvent(entry, iPhone);
      expect(onIPhone.allDay, isTrue);
      expect(onIPhone.startDate, DateTime(2026, 12, 26));
      expect(onIPhone.endDate, DateTime(2026, 12, 26, 23, 59, 59));
    });

    test('all-day dates are days in each phone’s own form', () {
      final entry = CalendarEntry.of(
        aMockEvent(allDay: true),
        aMockDate('d1', start: '2026-12-18T00:00', end: '2027-01-04T00:00'),
      );
      final onIPhone = toCalendarEvent(entry, iPhone);
      expect(onIPhone.allDay, isTrue);
      expect(onIPhone.timeZone, isNull);
      expect(onIPhone.startDate, DateTime(2026, 12, 18));
      expect(onIPhone.endDate, DateTime(2027, 1, 3, 23, 59, 59));

      final onAndroid = toCalendarEvent(entry, android);
      expect(onAndroid.allDay, isTrue);
      expect(onAndroid.timeZone, 'UTC');
      expect(onAndroid.startDate, DateTime.utc(2026, 12, 18));
      expect(onAndroid.endDate, DateTime.utc(2027, 1, 4));
    });
  });
}
