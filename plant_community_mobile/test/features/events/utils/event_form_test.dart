/// The cases of web/src/utils/eventForm.test.ts, then the phone's own.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/utils/event_form.dart';

import '../support/event_builders.dart';

final _now = DateTime.parse('2026-12-25T03:00:00Z');

/// Northside Winter Market: Saturday Jan 9, 2027, 9 AM to 3 PM.
final _form = emptyForm(_now, 'America/Los_Angeles').copyWith(
  title: 'Northside Winter Market',
  category: 'farmers-market',
  startDate: '2027-01-09',
  startTime: '09:00',
  endDate: '2027-01-09',
  endTime: '15:00',
  venueName: 'Northside Curling Club',
  address: '305 Northside Drive',
  city: 'Calgary',
  region: 'AB',
  country: 'CA',
);
final _weekly = _form.copyWith(
  repeats: true,
  interval: 1,
  weekdays: [5],
  until: '2027-05-08',
);

const _formBody = <String, Object?>{
  'title': 'Northside Winter Market',
  'description': '',
  'category': 'farmers-market',
  'venue_name': 'Northside Curling Club',
  'address': '305 Northside Drive',
  'city': 'Calgary',
  'region': 'AB',
  'country': 'CA',
  'online_url': '',
  'external_url': '',
  'timezone': 'America/Los_Angeles',
  'all_day': false,
  'start_date': '2027-01-09',
  'start_time': '09:00',
  'end_date': '2027-01-09',
  'end_time': '15:00',
  'repeat': null,
};
const _noPlace = <String, Object?>{
  'venue_name': '',
  'address': '',
  'city': '',
  'region': '',
  'country': '',
};

/// A saved event, as the web's tests have it.
const _saved = <String, Object?>{
  'title': 'Riverside Farmers Market',
  'description': 'Thirty growers.\n\nFree parking.',
  'venue_name': 'Riverside Hall',
  'address': '1180 Bow Trail',
  'city': 'Calgary',
  'region': 'AB',
  'country': 'CA',
  'online_url': '',
  'external_url': 'https://example.com/',
  'timezone': 'America/Edmonton',
  'all_day': false,
  'start_date': '2026-12-19',
  'start_time': '09:00',
  'end_date': '2026-12-19',
  'end_time': '15:00',
  'repeat': {
    'interval': 1,
    'weekdays': [5],
    'until': '2027-04-24',
  },
};

EventDetail _detail(Map<String, Object?> saved) => EventDetail.fromJson({
  ...saved,
  'category': {'slug': 'farmers-market', 'name': 'Farmers market'},
  'is_online': saved['online_url'] != '' && saved['city'] == '',
});

EventDateRow _next(
  String day, {
  String start = '09:00',
  String end = '15:00',
  String? endDay,
}) => aMockDate('next', start: '${day}T$start', end: '${endDay ?? day}T$end');

void main() {
  group('emptyForm', () {
    test('starts_tomorrow_by_the_calendar_of_the_zone', () {
      // Already Dec 25 in UTC, still Dec 24 in Los Angeles.
      final empty = emptyForm(_now, 'America/Los_Angeles');
      expect(empty.timezone, 'America/Los_Angeles');
      expect(empty.startDate, '2026-12-25');
      expect(empty.endDate, '2026-12-25');
      expect(empty.startTime, '09:00');
      expect(empty.endTime, '15:00');
      expect(empty.repeats, isFalse);
      expect(empty.weekdays, [4]);
      expect(empty.place, EventPlace.inPerson);
      expect(empty.category, '');
      expect(emptyForm(_now, 'Asia/Tokyo').startDate, '2026-12-26');
      expect(emptyForm(_now.toLocal(), 'America/Los_Angeles'), empty);
    });

    test('takes_the_country_from_the_zone', () {
      expect(emptyForm(_now, 'America/Toronto').country, 'CA');
      expect(emptyForm(_now, 'America/Chicago').country, 'US');
      expect(emptyForm(_now, 'America/Mexico_City').country, 'MX');
    });

    test('leaves_the_country_to_the_host_where_the_zone_does_not_tell', () {
      for (final zone in [
        'America/Detroit',
        'America/Boise',
        'America/Monterrey',
        'Asia/Tokyo',
      ]) {
        expect(emptyForm(_now, zone).country, '', reason: zone);
      }
      expect(
        check(emptyForm(_now, 'America/Detroit'))['country'],
        'Pick a country.',
      );
    });

    test('asks_for_a_zone_when_the_phone_has_none', () {
      final empty = emptyForm(_now.toLocal(), '');
      expect(empty.startDate, '2026-12-26');
      expect(check(empty)['timezone'], 'Pick a time zone.');
    });
  });

  group('toBody', () {
    test('the_body_matches_the_web', () {
      expect(
        toBody(_form.copyWith(title: '  Northside Winter Market ')),
        _formBody,
      );
      expect(toBody(_weekly), {
        ..._formBody,
        'repeat': {
          'interval': 1,
          'weekdays': [5],
          'until': '2027-05-08',
        },
      }, reason: 'weekly market');
      expect(toBody(_form.copyWith(allDay: true, endDate: '2027-01-12')), {
        ..._formBody,
        'all_day': true,
        'start_time': null,
        'end_date': '2027-01-12',
        'end_time': null,
      }, reason: 'all-day sale');
      expect(
        toBody(
          _form.copyWith(
            place: EventPlace.online,
            onlineUrl: 'https://meet.example.com/a',
          ),
        ),
        {..._formBody, ..._noPlace, 'online_url': 'https://meet.example.com/a'},
        reason: 'online talk',
      );
    });

    test('two_repeat_days_go_in_order', () {
      final form = _weekly.copyWith(interval: 2, weekdays: [5, 2]);
      expect(toBody(form)['repeat'], {
        'interval': 2,
        'weekdays': [2, 5],
        'until': '2027-05-08',
      });
      expect(form.weekdays, [5, 2]);
    });

    test('an_in_person_event_keeps_its_link_to_itself', () {
      final form = _form.copyWith(onlineUrl: 'https://meet.example.com/a');
      expect(toBody(form)['online_url'], '');
      expect(toBody(form.copyWith(alsoOnline: true)), {
        ..._formBody,
        'online_url': 'https://meet.example.com/a',
      });
    });

    test('completes_a_web_address_typed_without_https', () {
      String? sent(String typed) =>
          toBody(_form.copyWith(externalUrl: typed))['external_url'] as String?;
      expect(sent(' example.com/shop '), 'https://example.com/shop');
      expect(sent('http://example.com'), 'http://example.com');
      expect(sent('HTTPS://example.com'), 'HTTPS://example.com');
      expect(sent('  '), '');
    });
  });

  group('fromEvent', () {
    const link = {'online_url': 'https://meet.example.com/a'};
    const cases = <String, Map<String, Object?>>{
      'a weekly event': {},
      'a single event': {'repeat': null},
      'an all-day event': {
        'all_day': true,
        'start_time': null,
        'end_time': null,
        'repeat': null,
      },
      'an online event': {..._noPlace, ...link},
      'one both in person and online': link,
    };
    for (final MapEntry(key: name, value: over) in cases.entries) {
      test('gives_back_what_the_event_has: $name', () {
        final saved = {..._saved, ...over};
        final form = fromEvent(_detail(saved));
        expect(toBody(form), {...saved, 'category': 'farmers-market'});
        expect(check(form), isEmpty);
      });
    }

    test('fills_in_what_is_switched_off', () {
      final form = fromEvent(
        _detail({
          ..._saved,
          'all_day': true,
          'start_time': null,
          'end_time': null,
          'repeat': null,
        }),
      );
      expect(form.startTime, '09:00');
      expect(form.endTime, '15:00');
      expect(form.repeats, isFalse);
      expect(form.interval, 1);
      expect(form.weekdays, [5]);
    });
  });

  group('repeatPreview', () {
    test('counts_by_the_calendar_first_and_last_date_included', () {
      expect(repeatPreview(_weekly), '18 Saturdays, from Jan 9 to May 8');
    });

    test('counts_two_weekdays_every_other_week_from_the_first_dates_week', () {
      // Weeks of Jan 4, Jan 18 and Feb 1: Sat 9; Wed 20, Sat 23; Wed Feb 3,
      // Sat 6.
      final two = _weekly.copyWith(
        interval: 2,
        weekdays: [5, 2],
        until: '2027-02-06',
      );
      expect(repeatPreview(two), '5 dates, from Jan 9 to Feb 6');
      expect(
        repeatPreview(two.copyWith(until: '2027-02-05')),
        '4 dates, from Jan 9 to Feb 3',
      );
    });

    test('names_the_last_date_there_is_not_the_day_the_repeat_ends', () {
      expect(
        repeatPreview(_weekly.copyWith(until: '2027-01-22')),
        '2 Saturdays, from Jan 9 to Jan 16',
      );
    });

    test('gives_the_year_where_it_changes_and_one_date_alone', () {
      expect(
        repeatPreview(_weekly.copyWith(until: '2028-01-08')),
        '53 Saturdays, from Jan 9, 2027 to Jan 8, 2028',
      );
      expect(
        repeatPreview(_weekly.copyWith(until: '2027-01-10')),
        '1 Saturday, Jan 9',
      );
    });

    test('says_nothing_while_the_rule_is_not_one_that_can_be_sent', () {
      expect(repeatPreview(_form), '');
      expect(repeatPreview(_weekly.copyWith(repeats: false)), '');
      expect(repeatPreview(_weekly.copyWith(until: '')), '');
      expect(repeatPreview(_weekly.copyWith(weekdays: [])), '');
      expect(repeatPreview(_weekly.copyWith(weekdays: [4])), '');
      expect(repeatPreview(_weekly.copyWith(until: '2029-01-01')), '');
      expect(repeatPreview(_weekly.copyWith(startDate: '0202-01-09')), '');
      // What the model reads a missing number as.
      expect(repeatPreview(_weekly.copyWith(interval: 0)), '');
    });
  });

  group('check', () {
    test('finds_nothing_wrong_with_a_full_form', () {
      expect(check(_form), isEmpty);
      expect(check(_weekly), isEmpty);
      expect(
        check(
          _form.copyWith(
            place: EventPlace.online,
            onlineUrl: 'example.com/a',
            city: '',
          ),
        ),
        isEmpty,
      );
    });

    test('a_missing_name_and_category', () {
      expect(check(_form.copyWith(title: '  ', category: '')), {
        'title': 'Give your event a name.',
        'category': 'Pick a category.',
      });
    });

    test('an_end_before_the_start_on_whichever_input_is_wrong', () {
      const before = 'The end is before the start.';
      expect(check(_form.copyWith(endTime: '08:00')), {'end_time': before});
      expect(check(_form.copyWith(endTime: '09:00')), {
        'end_time': 'The end must be after the start.',
      });
      expect(check(_form.copyWith(endDate: '2027-01-08')), {
        'end_date': before,
      });
      expect(check(_form.copyWith(allDay: true, endDate: '2027-01-08')), {
        'end_date': before,
      });
      expect(check(_form.copyWith(allDay: true)), isEmpty);
    });

    test('missing_dates_and_times_unless_it_lasts_all_day', () {
      final blank = _form.copyWith(startDate: '', startTime: '', endTime: '');
      expect(check(blank), {
        'start_date': 'Pick a date.',
        'start_time': 'Pick a start time.',
        'end_time': 'Pick an end time.',
      });
      expect(check(blank.copyWith(allDay: true)).keys, ['start_date']);
      expect(check(_form.copyWith(endDate: '')), {'end_date': 'Pick a date.'});
      expect(
        check(_form.copyWith(startDate: '0027-01-09')),
        contains('start_date'),
      );
    });

    test('60_days_at_most_the_last_day_of_an_all_day_event_included', () {
      const long = {'end_date': 'An event can last up to 60 days.'};
      final timed = _form.copyWith(endDate: '2027-03-10', endTime: '09:00');
      expect(check(timed), isEmpty);
      expect(check(timed.copyWith(endTime: '09:01')), long);
      final allDay = _form.copyWith(allDay: true, endDate: '2027-03-09');
      expect(check(allDay), isEmpty);
      expect(check(allDay.copyWith(endDate: '2027-03-10')), long);
    });

    test('24_hours_at_most_for_each_date_of_a_repeat', () {
      const long = {
        'end_date': 'Each date of a repeating event can last up to 24 hours.',
      };
      final night = _weekly.copyWith(endDate: '2027-01-10', endTime: '09:00');
      expect(check(night), isEmpty);
      expect(check(night.copyWith(endTime: '09:01')), long);
      expect(
        check(_weekly.copyWith(allDay: true, endDate: '2027-01-10')),
        long,
      );
    });

    test('a_first_date_that_is_not_one_of_the_repeat_days', () {
      expect(check(_weekly.copyWith(weekdays: [4])), {
        'start_date': 'This is a Saturday, which isn’t one of the repeat days.',
      });
    });

    test('no_repeat_days_and_no_last_date', () {
      expect(check(_weekly.copyWith(weekdays: [], until: '')), {
        'repeat.weekdays': 'Pick at least one day.',
        'repeat.until': 'Pick the last date.',
      });
    });

    test('a_last_date_before_the_first_or_over_12_months_after_it', () {
      const long = {'repeat.until': 'An event can repeat for up to 12 months.'};
      expect(check(_weekly.copyWith(until: '2027-01-08')), {
        'repeat.until': 'The last date is before the first.',
      });
      expect(check(_weekly.copyWith(until: '2028-01-09')), isEmpty);
      expect(check(_weekly.copyWith(until: '2028-01-10')), long);
      // A year after Feb 29 is Feb 28, as on the server.
      final leap = _weekly.copyWith(
        startDate: '2028-02-29',
        endDate: '2028-02-29',
        weekdays: [1],
      );
      expect(check(leap.copyWith(until: '2029-02-28')), isEmpty);
      expect(check(leap.copyWith(until: '2029-03-01')), long);
    });

    test('a_city_needs_its_region_two_can_share_a_name', () {
      expect(
        check(
          _form.copyWith(venueName: '', city: ' ', region: '', country: ''),
        ),
        {
          'venue_name': 'Say where it takes place.',
          'city': 'Add the city.',
          // The country first: it decides what there is to pick from.
          'country': 'Pick a country.',
        },
      );
      expect(check(_form.copyWith(region: '')), {
        'region': 'Pick a province or state.',
      });
    });

    test('a_join_link_stands_in_for_the_venue', () {
      final both = _form.copyWith(
        venueName: '',
        alsoOnline: true,
        onlineUrl: 'example.com/a',
      );
      expect(check(both), isEmpty);
      expect(check(both.copyWith(alsoOnline: false)), contains('venue_name'));
    });

    test('a_link_to_join_only_online_and_links_that_can_be_opened', () {
      const bad = 'Check this link. It should look like https://example.com.';
      final online = _form.copyWith(place: EventPlace.online, city: '');
      expect(check(online), {'online_url': 'Add the link people join with.'});
      expect(check(online.copyWith(onlineUrl: 'javascript:alert(1)')), {
        'online_url': bad,
      });
      expect(check(_form.copyWith(externalUrl: 'two words')), {
        'external_url': bad,
      });
      expect(check(_form.copyWith(onlineUrl: 'two words')), isEmpty);
    });

    test('a_link_counts_as_it_is_sent_https_included', () {
      String link(int length) => 'example.com/${'a' * (length - 12)}';
      const long = 'This link is too long. Use one of up to 500 characters.';
      expect(check(_form.copyWith(externalUrl: link(492))), isEmpty);
      expect(check(_form.copyWith(externalUrl: link(493))), {
        'external_url': long,
      });
      expect(
        check(_form.copyWith(place: EventPlace.online, onlineUrl: link(493))),
        {'online_url': long},
      );
    });
  });

  test('shownFields_follows_what_is_switched_on', () {
    expect(shownFields(_form), [
      'title',
      'category',
      'all_day',
      'start_date',
      'start_time',
      'end_date',
      'end_time',
      'timezone',
      'venue_name',
      'address',
      'city',
      'region',
      'country',
      'description',
      'external_url',
    ]);
    expect(
      shownFields(_weekly),
      containsAllInOrder([
        'timezone',
        'repeat.interval',
        'repeat.weekdays',
        'repeat.until',
        'venue_name',
      ]),
    );
    final allDay = shownFields(_form.copyWith(allDay: true));
    expect(allDay, isNot(contains('start_time')));
    expect(allDay, isNot(contains('end_time')));
    final online = shownFields(_form.copyWith(place: EventPlace.online));
    expect(online, isNot(contains('city')));
    expect(online, contains('online_url'));
    expect(
      shownFields(_form.copyWith(alsoOnline: true)),
      contains('online_url'),
    );
  });

  group('moveStart', () {
    test('moves_the_end_along_and_the_repeat_day_with_it', () {
      final night = _weekly.copyWith(endDate: '2027-01-10');
      expect(
        moveStart(night, '2027-01-15', '2027-01-09'),
        night.copyWith(
          startDate: '2027-01-15',
          endDate: '2027-01-16',
          weekdays: [4],
        ),
      );
    });

    test('keeps_repeat_days_the_host_chose', () {
      final two = _weekly.copyWith(weekdays: [2, 5]);
      expect(moveStart(two, '2027-01-13', '2027-01-09').weekdays, [2, 5]);
      final other = _weekly.copyWith(weekdays: [2]);
      expect(moveStart(other, '2027-01-15', '2027-01-09').weekdays, [2]);
    });

    test('leaves_the_end_alone_without_two_full_dates', () {
      expect(
        moveStart(_form, '0002-01-15', '2027-01-09'),
        _form.copyWith(startDate: '0002-01-15'),
      );
      expect(moveStart(_form, '2027-01-15', '').endDate, '2027-01-09');
    });
  });

  group('changedBody', () {
    Map<String, Object?> changed(EventFormState from, EventFormState to) =>
        changedBody(toBody(from), toBody(to));

    test('is_empty_when_nothing_changed_spaces_around_a_text_included', () {
      expect(changed(_weekly, _weekly.copyWith()), isEmpty);
      expect(
        changed(_form, _form.copyWith(title: ' Northside Winter Market ')),
        isEmpty,
      );
    });

    test('a_text_goes_alone', () {
      expect(changed(_weekly, _weekly.copyWith(title: 'Swap')), {
        'title': 'Swap',
      });
      expect(
        changed(
          _weekly,
          _weekly.copyWith(externalUrl: 'example.com', category: 'other'),
        ),
        {'external_url': 'https://example.com', 'category': 'other'},
      );
    });

    test('a_time_a_zone_or_an_address_goes_alone', () {
      expect(changed(_weekly, _weekly.copyWith(endTime: '16:00')), {
        'end_time': '16:00',
      });
      expect(changed(_weekly, _weekly.copyWith(timezone: 'America/Toronto')), {
        'timezone': 'America/Toronto',
      });
      expect(changed(_form, _form.copyWith(address: '1 Main Street')), {
        'address': '1 Main Street',
      });
    });

    test('all_day_on_takes_the_times_away_and_off_brings_both', () {
      final allDay = _form.copyWith(allDay: true);
      expect(changed(_form, allDay), {
        'all_day': true,
        'start_time': null,
        'end_time': null,
      });
      expect(changed(allDay, _form), {
        'all_day': false,
        'start_time': '09:00',
        'end_time': '15:00',
      });
    });

    test('online_clears_the_place_and_in_person_clears_the_link', () {
      final online = _form.copyWith(
        place: EventPlace.online,
        onlineUrl: 'https://a.example',
      );
      expect(changed(_form, online), {
        ..._noPlace,
        'online_url': 'https://a.example',
      });
      expect(changed(online, _form), {
        'venue_name': 'Northside Curling Club',
        'address': '305 Northside Drive',
        'city': 'Calgary',
        'region': 'AB',
        'country': 'CA',
        'online_url': '',
      });
    });

    test('a_repeat_goes_whole_and_without_the_first_date', () {
      const repeat = {
        'interval': 1,
        'weekdays': [5],
        'until': '2027-04-24',
      };
      expect(changed(_weekly, _weekly.copyWith(until: '2027-04-24')), {
        'repeat': repeat,
      });
      expect(changed(_weekly, _weekly.copyWith(repeats: false)), {
        'repeat': null,
      });
      expect(changed(_form, _weekly.copyWith(until: '2027-04-24')), {
        'repeat': repeat,
      });
    });
  });

  group('stopRepeat', () {
    final running = _weekly.copyWith(
      startDate: '2026-12-19',
      endDate: '2026-12-19',
    );
    final stopped = running.copyWith(repeats: false);

    test('moves_a_first_date_that_is_over_to_the_next_one', () {
      expect(
        stopRepeat(running, running, _next('2026-12-26')),
        stopped.copyWith(startDate: '2026-12-26', endDate: '2026-12-26'),
      );
    });

    test('keeps_the_times_that_date_has_of_its_own', () {
      final next = _next(
        '2026-12-26',
        start: '20:00',
        end: '02:00',
        endDay: '2026-12-27',
      );
      expect(
        stopRepeat(running, running, next),
        stopped.copyWith(
          startDate: '2026-12-26',
          startTime: '20:00',
          endDate: '2026-12-27',
          endTime: '02:00',
        ),
      );
    });

    test('keeps_what_the_host_has_already_put_in', () {
      final next = _next('2026-12-26', start: '08:00', end: '14:00');
      expect(
        stopRepeat(running.copyWith(startTime: '10:00'), running, next),
        stopped.copyWith(
          startDate: '2026-12-26',
          startTime: '10:00',
          endDate: '2026-12-26',
        ),
      );
      final moved = running.copyWith(
        startDate: '2027-02-06',
        endDate: '2027-02-06',
      );
      expect(stopRepeat(moved, running, next), moved.copyWith(repeats: false));
    });

    test('any_one_edit_of_the_times_keeps_them_all', () {
      final next = _next('2026-12-26', start: '08:00', end: '14:00');
      expect(
        stopRepeat(running.copyWith(endTime: '16:00'), running, next),
        stopped.copyWith(
          startDate: '2026-12-26',
          endDate: '2026-12-26',
          endTime: '16:00',
        ),
      );
      expect(
        stopRepeat(running.copyWith(endDate: '2026-12-20'), running, next),
        stopped.copyWith(startDate: '2026-12-26', endDate: '2026-12-27'),
      );
      expect(
        stopRepeat(running.copyWith(allDay: true), running, next),
        stopped.copyWith(
          allDay: true,
          startDate: '2026-12-26',
          endDate: '2026-12-26',
        ),
      );
    });

    test('keeps_the_repeat_day_for_when_it_is_turned_back_on', () {
      // The next date is on another weekday than the rule's.
      final edited = running.copyWith(endTime: '16:00');
      expect(stopRepeat(edited, running, _next('2026-12-27')).weekdays, [5]);
    });

    test('an_all_day_date_ends_on_its_last_day_not_the_midnight_after', () {
      final allDay = running.copyWith(allDay: true);
      final next = _next(
        '2026-12-26',
        start: '00:00',
        end: '00:00',
        endDay: '2026-12-27',
      );
      expect(
        stopRepeat(allDay, allDay, next),
        stopped.copyWith(
          allDay: true,
          startDate: '2026-12-26',
          endDate: '2026-12-26',
        ),
      );
    });

    test('with_no_date_to_come_only_turns_it_off', () {
      expect(stopRepeat(running, running, null), stopped);
    });
  });

  test('lockOf', () {
    expect(lockOf(anEvent(upcoming: [aDate(1)])), isNull);
    expect(lockOf(anEvent()), ScheduleLock.over);
    expect(
      lockOf(anEvent(status: EventStatus.cancelled, upcoming: [aDate(1)])),
      ScheduleLock.cancelled,
    );
  });

  test('isSchedule_is_what_the_dates_come_from', () {
    expect(toBody(_form).keys.where(isSchedule), [
      'timezone',
      'all_day',
      'start_date',
      'start_time',
      'end_date',
      'end_time',
      'repeat',
    ]);
    expect(isSchedule('repeat.until'), isTrue);
  });

  group('where the phone differs from the web', () {
    test('a_day_that_is_not_on_the_calendar_is_no_date', () {
      expect(isDay('2028-02-29'), isTrue);
      for (final day in ['2027-02-29', '2027-13-01', '2027-1-9', '']) {
        expect(isDay(day), isFalse, reason: day);
      }
      expect(check(_form.copyWith(startDate: '2027-02-29')), {
        'start_date': 'Pick a date.',
      });
    });

    test('a_time_that_cannot_be_read_is_asked_for', () {
      expect(check(_form.copyWith(startTime: 'soon', endTime: '24:00')), {
        'start_time': 'Pick a start time.',
        'end_time': 'Pick an end time.',
      });
    });

    test('a_link_the_server_would_refuse_is_refused_here', () {
      Map<String, String> tried(String link) =>
          check(_form.copyWith(externalUrl: link));
      for (final link in [
        'https://example.com/two words',
        'https://a<b.com',
        'https://exa%20mple.com',
        'https://example.com:99999',
        'https://example.com:',
        r'https://example.com\shop',
        'https://me@example.com',
        'me@example.com',
        'https:/example.com',
        'ftp://example.com',
        'https://?q=1',
        'https://',
      ]) {
        expect(tried(link).keys, ['external_url'], reason: link);
      }
      for (final link in [
        'https://bücher.de/regal',
        'http://example.com:8080?q=1',
        'example.com#top',
        'https://example.com/50%25/ü?to=me@example.com',
        'https://[::1]/',
      ]) {
        expect(tried(link), isEmpty, reason: link);
      }
    });

    test('a_link_is_counted_in_code_points_as_the_server_does', () {
      final link = 'https://example.com/${'🌱' * 480}';
      expect(check(_form.copyWith(externalUrl: link)), isEmpty);
      expect(check(_form.copyWith(externalUrl: '$link🌱')), isNotEmpty);
    });
  });

  group('EventFormState', () {
    test('is_equal_by_its_values', () {
      final same = _weekly.copyWith(weekdays: [5]);
      expect(same, _weekly);
      expect(same.hashCode, _weekly.hashCode);
    });

    test('a_thread_is_off_and_its_forum_asked_for_only_when_on', () {
      final fresh = emptyForm(_now, 'America/Edmonton');
      expect(fresh.thread, isFalse);
      expect(fresh.forum, '');
      expect(check(_form), isEmpty);
      final on = _form.copyWith(thread: true);
      expect(check(on), {'forum': 'Pick a forum for the thread.'});
      expect(check(on.copyWith(forum: 'local-meetups')), isEmpty);
      expect(shownFields(_form), isNot(contains('forum')));
      expect(shownFields(on).last, 'forum');
    });

    // With it, a retry in another forum would publish the event twice.
    test('the_thread_is_no_part_of_the_event_itself', () {
      expect(
        toBody(_form.copyWith(thread: true, forum: 'local-meetups')),
        toBody(_form),
      );
    });

    test('repeat_days_are_the_same_in_any_order', () {
      final a = _weekly.copyWith(weekdays: [2, 5]);
      final b = _weekly.copyWith(weekdays: [5, 2]);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('every_value_counts_and_is_copied', () {
      final others = [
        _form.copyWith(title: 'x'),
        _form.copyWith(category: 'x'),
        _form.copyWith(allDay: true),
        _form.copyWith(startDate: 'x'),
        _form.copyWith(startTime: 'x'),
        _form.copyWith(endDate: 'x'),
        _form.copyWith(endTime: 'x'),
        _form.copyWith(timezone: 'x'),
        _form.copyWith(repeats: true),
        _form.copyWith(interval: 2),
        _form.copyWith(weekdays: [0]),
        _form.copyWith(until: 'x'),
        _form.copyWith(place: EventPlace.online),
        _form.copyWith(alsoOnline: true),
        _form.copyWith(venueName: 'x'),
        _form.copyWith(address: 'x'),
        _form.copyWith(city: 'x'),
        _form.copyWith(region: 'x'),
        _form.copyWith(country: 'x'),
        _form.copyWith(onlineUrl: 'x'),
        _form.copyWith(description: 'x'),
        _form.copyWith(externalUrl: 'x'),
        _form.copyWith(thread: true),
        _form.copyWith(forum: 'x'),
      ];
      expect({_form, ...others}, hasLength(others.length + 1));
      for (final other in others) {
        expect(other.copyWith(), other);
      }
    });
  });
}
