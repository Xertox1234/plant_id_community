import 'package:plant_community_mobile/features/events/models/event.dart';

const testCategory = EventCategory(slug: 'market', name: 'Market');
const testHost = MemberCard(username: 'demo_host');

/// A date [day] days after 1 January 2027, known as `d<day>`.
EventDateRow aDate(
  int day, {
  Reply? myReply,
  int attending = 0,
  bool cancelled = false,
}) {
  final start = DateTime.utc(2027, 1, 1 + day, 16);
  return EventDateRow(
    uuid: 'd$day',
    startsAt: start,
    endsAt: start.add(const Duration(hours: 3)),
    localStart: '',
    localEnd: '',
    localDate: '',
    myReply: myReply,
    attendingCount: attending,
    cancelled: cancelled,
  );
}

/// The list's row of [aDate], for the event [slug].
DateCard aCard(
  int day, {
  String slug = 'swap',
  Reply? myReply,
  int attending = 0,
}) {
  final row = aDate(day, myReply: myReply, attending: attending);
  return DateCard(
    uuid: row.uuid,
    startsAt: row.startsAt,
    endsAt: row.endsAt,
    localStart: '',
    localEnd: '',
    localDate: '',
    myReply: myReply,
    attendingCount: attending,
    event: EventSummary(
      slug: slug,
      title: slug,
      category: testCategory,
      timezone: 'America/Edmonton',
      host: testHost,
    ),
  );
}

EventDetail anEvent({
  String slug = 'swap',
  EventStatus status = EventStatus.live,
  EventDateRow? next,
  List<EventDateRow> upcoming = const [],
  int? count,
  List<EventDateRow> past = const [],
}) => EventDetail(
  slug: slug,
  title: slug,
  category: testCategory,
  timezone: 'America/Edmonton',
  host: testHost,
  status: status,
  startDate: '2027-01-01',
  endDate: '2027-01-01',
  nextDate: next ?? upcoming.firstOrNull,
  upcomingDates: upcoming,
  upcomingDatesCount: count ?? upcoming.length,
  pastDates: past,
);
