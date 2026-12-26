import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';

/// A payload as recorded from the demo server, typed as it arrives.
Map<String, dynamic> recorded(String name) =>
    jsonDecode(
          File('test/features/events/support/$name.json').readAsStringSync(),
        )
        as Map<String, dynamic>;

void main() {
  test('parses_a_recurring_event', () {
    final event = EventDetail.fromJson(recorded('recurring_event'));

    expect(event.title, 'Riverside Farmers Market');
    expect(event.coverUrl, startsWith('http://localhost:8010/media/'));
    expect(event.category.slug, 'farmers-market');
    expect(event.venueName, 'Riverside Community Hall');
    expect(event.city, 'Calgary');
    expect(event.region, 'AB');
    expect(event.country, 'CA');
    expect(event.timezone, 'America/Edmonton');
    expect(event.isOnline, isFalse);
    expect(event.allDay, isFalse);
    expect(event.status, EventStatus.live);
    expect(event.repeatText, 'Every Saturday until Apr 24, 2027');
    expect(event.host.username, 'demo_host');
    expect(event.host.avatarUrl, isNull);
    expect(event.address, '1180 Cottonwood Lane');
    expect(event.repeat!.interval, 1);
    expect(event.repeat!.weekdays, [5]);
    expect(event.repeat!.until, '2027-04-24');
    expect(event.startDate, '2026-12-26');
    expect(event.startTime, '09:00');
    expect(event.endTime, '15:00');
    expect(event.canEdit, isFalse);
    expect(event.cancelScope, isNull);
    expect(event.hasReported, isFalse);
    expect(event.upcomingDatesCount, 18);
    expect(event.upcomingDates, hasLength(3));
    expect(event.pastDates, isEmpty);
    expect(event.discussion, isNull);

    final next = event.nextDate!;
    expect(next.uuid, '05d0e07d-9fc8-447b-bb87-1c07fbe29f67');
    expect(next.startsAt, DateTime.utc(2026, 12, 26, 15));
    expect(next.endsAt, DateTime.utc(2026, 12, 26, 21));
    // Wall time stays the server's string: never derived from the instant.
    expect(next.localStart, '2026-12-26T09:00');
    expect(next.localEnd, '2026-12-26T15:00');
    expect(next.localDate, '2026-12-26');
    expect(next.note, 'Indoors today');
    expect(next.cancelled, isFalse);
    expect(next.myReply, isNull);
    expect(next.canRestore, isFalse);
    expect(event.upcomingDates[1].cancelled, isTrue);
  });

  // The demo events are online or all-day, not both: one of each.
  test('parses_an_online_all_day_event', () {
    final online = EventDetail.fromJson(recorded('online_event'));
    expect(online.isOnline, isTrue);
    expect(online.onlineUrl, 'https://example.com/live/winter-light');
    expect(online.venueName, '');
    expect(online.timezone, 'America/Toronto');
    expect(online.repeat, isNull);

    final allDay = EventDetail.fromJson(recorded('all_day_event'));
    expect(allDay.allDay, isTrue);
    expect(allDay.startTime, isNull);
    expect(allDay.endTime, isNull);
    expect(allDay.endDate, '2027-01-03');
    expect(allDay.externalUrl, 'https://example.com/fern-and-fable');
    expect(allDay.nextDate!.localEnd, '2027-01-04T00:00');
  });

  test('a_list_row_carries_its_event', () {
    final detail = recorded('online_event');
    final card = DateCard.fromJson({
      ...detail['next_date'] as Map<String, dynamic>,
      'my_reply': 'not_attending',
      'event': detail,
    });
    expect(card.event.slug, detail['slug']);
    expect(card.myReply, Reply.notAttending);
  });

  test('unknown_status_or_missing_field_does_not_throw', () {
    final event = EventDetail.fromJson({
      'status': 'postponed',
      'next_date': {'my_reply': 'maybe', 'starts_at': 'soon'},
      'discussion': {'state': 'archived'},
      'upcoming_dates': ['nonsense'],
    });
    expect(event.status, EventStatus.live);
    expect(event.title, '');
    expect(event.host.username, '');
    expect(event.nextDate!.myReply, isNull);
    expect(event.upcomingDates, isEmpty);
    expect(event.discussion, isNull);

    expect(EventOptions.fromJson(const {}).categories, isEmpty);
    expect(DateCard.fromJson(const {}).event.slug, '');
  });

  // The recorded payloads are signed out: this is what a host is sent.
  test('reads_what_only_the_host_is_sent', () {
    final event = EventDetail.fromJson(
      jsonDecode('''
        {"category": {"slug": "market", "name": "Market"},
         "can_edit": true, "can_restore": true, "has_reported": true,
         "cancel_scope": {"dates": 3, "people": 7},
         "past_dates": [{"uuid": "d0", "attending_count": 2,
           "my_reply": "attending", "can_restore": false}],
         "upcoming_dates": [{"uuid": "d1", "cancelled": true,
           "can_restore": true}]}
      ''')
          as Map<String, dynamic>,
    );
    expect(event.category.name, 'Market');
    expect(event.canEdit, isTrue);
    expect(event.canRestore, isTrue);
    expect(event.hasReported, isTrue);
    expect(event.cancelScope, (dates: 3, people: 7));
    expect(event.pastDates.single.attendingCount, 2);
    expect(event.pastDates.single.myReply, Reply.attending);
    expect(event.upcomingDates.single.canRestore, isTrue);
  });

  test('a_thread_is_opened_by_the_number_in_its_address', () {
    int? idOf(String? url) =>
        EventDiscussion(state: DiscussionState.open, url: url).topicId;

    expect(idOf('/forum/12-local-meetups/42-riverside-market'), 42);
    expect(idOf('/forum/12-local-meetups/42-riverside-market/'), 42);
    for (final odd in [
      null,
      '',
      '/forum/topics/7/repotting/',
      '/forum/12-local-meetups',
      '/forum/12-local-meetups/riverside-market',
      '/forum/12-local-meetups/42-riverside/99-more',
      '/forum/12-local-meetups/0-none',
      '/forum/12-local-meetups/99999999999999999999-too-large',
      '/blog/12-local-meetups/42-riverside-market',
      'https://elsewhere.test/forum/12-local-meetups/42-riverside-market',
    ]) {
      expect(idOf(odd), isNull, reason: '$odd');
    }
  });

  test('reads_each_discussion_state', () {
    EventDiscussion? parse(Map<String, dynamic> discussion) =>
        EventDetail.fromJson({'discussion': discussion}).discussion;

    final open = parse({
      'state': 'open',
      'url': '/forum/topics/7/repotting/',
      'place': 'Help',
      'replies': 3,
    })!;
    expect(open.state, DiscussionState.open);
    expect(open.url, '/forum/topics/7/repotting/');
    expect(open.place, 'Help');
    expect(open.replies, 3);
    for (final state in ['available', 'pending', 'hidden']) {
      expect(parse({'state': state})!.state.name, state);
    }
  });

  test('reads_the_form_options', () {
    final options = EventOptions.fromJson(
      jsonDecode('''
        {"can_create": true, "has_hosted": true,
         "categories": [{"slug": "market", "name": "Market"}],
         "countries": [{"code": "CA", "name": "Canada",
           "regions": [{"code": "AB", "name": "Alberta"}]}],
         "cities": [{"key": "CA|AB|calgary", "label": "Calgary"}]}
      ''')
          as Map<String, dynamic>,
    );
    expect(options.canCreate, isTrue);
    expect(options.hasHosted, isTrue);
    expect(options.categories.single.name, 'Market');
    expect(options.countries.single.regions.single.code, 'AB');
    expect(options.cities.single.key, 'CA|AB|calgary');
  });

  test('a_patched_row_keeps_everything_else_and_can_drop_the_reply', () {
    final event = EventDetail.fromJson(recorded('recurring_event'));
    final card = DateCard.fromJson({
      ...recorded('recurring_event')['next_date'] as Map<String, dynamic>,
      'my_reply': 'attending',
      'event': recorded('recurring_event'),
    });

    final replied = card.copyWith(attendingCount: 4);
    expect(replied.myReply, Reply.attending);
    expect(replied.attendingCount, 4);
    expect(replied.event, same(card.event));
    expect(card.copyWith(clearMyReply: true).myReply, isNull);

    final patched = event.copyWith(hasReported: true);
    expect(patched.hasReported, isTrue);
    expect(patched.title, event.title);
    expect(patched.nextDate, same(event.nextDate));
    expect(event.copyWith(clearNextDate: true).nextDate, isNull);
    expect(event.copyWith(clearCoverUrl: true).coverUrl, isNull);
  });

  test('filters_are_equal_by_value', () {
    const a = EventFilters(category: 'market', city: 'CA|AB|calgary');
    // ignore: prefer_const_constructors
    final b = EventFilters(category: 'market', city: 'CA|AB|calgary');
    expect(b, a);
    expect(b.hashCode, a.hashCode);
    expect(const EventFilters(mine: MineFilter.hosting), isNot(a));
    expect(const EventFilters().when, EventsWhen.upcoming);
  });
}
