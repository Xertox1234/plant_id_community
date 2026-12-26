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

/// A list row with real times, for what is on screen. [start] and [end] are wall
/// time in Alberta, at UTC-6 all year: "2026-12-26T09:00".
DateCard aMockCard(
  String uuid, {
  String? slug,
  required String title,
  String category = 'market',
  required String start,
  required String end,
  bool allDay = false,
  bool online = false,
  String city = 'Calgary',
  String venue = '',
  String host = 'demo_host',
  String? coverUrl,
  String note = '',
  bool cancelled = false,
  Reply? myReply,
  int attending = 0,
}) => DateCard(
  uuid: uuid,
  startsAt: DateTime.parse('$start:00-06:00'),
  endsAt: DateTime.parse('$end:00-06:00'),
  localStart: start,
  localEnd: end,
  localDate: start.substring(0, 10),
  note: note,
  cancelled: cancelled,
  myReply: myReply,
  attendingCount: attending,
  event: EventSummary(
    slug: slug ?? uuid,
    title: title,
    coverUrl: coverUrl,
    category: EventCategory(slug: category, name: category),
    venueName: online ? '' : venue,
    city: online ? '' : city,
    region: online ? '' : 'AB',
    isOnline: online,
    timezone: 'America/Edmonton',
    allDay: allDay,
    host: MemberCard(username: host),
  ),
);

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
