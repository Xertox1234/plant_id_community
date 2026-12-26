import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/models/thread_event.dart';
import 'package:plant_community_mobile/features/forum/models/forum_board.dart';
import 'package:plant_community_mobile/features/forum/models/forum_category.dart';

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
  String? title,
  EventStatus status = EventStatus.live,
  EventDateRow? next,
  List<EventDateRow> upcoming = const [],
  int? count,
  List<EventDateRow> past = const [],
}) => EventDetail(
  slug: slug,
  title: title ?? slug,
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

/// One date with real times, for what is on an event's page. See [aMockCard].
EventDateRow aMockDate(
  String uuid, {
  required String start,
  required String end,
  String note = '',
  bool cancelled = false,
  Reply? myReply,
  int attending = 0,
  bool? canRestore,
}) => EventDateRow(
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
  canRestore: canRestore,
);

/// An event's page with everything on it that a member can see.
EventDetail aMockEvent({
  String slug = 'swap-ab12cd',
  String title = 'Riverside Farmers Market',
  String category = 'farmers-market',
  String categoryName = 'Farmers market',
  String? coverUrl,
  bool online = false,
  bool allDay = false,
  String venue = 'Riverside Community Hall',
  String address = '1180 Bow Trail',
  String host = 'riverside_market',
  String repeatText = 'Every Saturday until Apr 24, 2027',
  String description =
      'Thirty local growers and makers, every Saturday through the winter.\n\n'
      'Free parking behind the hall. Dogs on leads are welcome.',
  String onlineUrl = '',
  String externalUrl = '',
  EventStatus status = EventStatus.live,
  bool hasReported = false,
  EventRepeat? repeat,
  bool canEdit = false,
  bool canRestore = false,
  CancelScope? cancelScope,
  EventDiscussion? discussion,
  EventDateRow? next,
  List<EventDateRow> upcoming = const [],
  int? count,
  List<EventDateRow> past = const [],
}) => EventDetail(
  slug: slug,
  title: title,
  coverUrl: coverUrl,
  category: EventCategory(slug: category, name: categoryName),
  venueName: online ? '' : venue,
  address: online ? '' : address,
  city: online ? '' : 'Calgary',
  region: online ? '' : 'AB',
  isOnline: online,
  allDay: allDay,
  timezone: 'America/Edmonton',
  repeatText: repeatText,
  host: MemberCard(username: host),
  description: description,
  onlineUrl: onlineUrl,
  externalUrl: externalUrl,
  status: status,
  hasReported: hasReported,
  repeat: repeat,
  canEdit: canEdit,
  canRestore: canRestore,
  cancelScope: cancelScope,
  discussion: discussion,
  startDate: '2026-12-26',
  endDate: '2026-12-26',
  nextDate:
      next ??
      (status == EventStatus.live
          ? upcoming.where((row) => !row.cancelled).firstOrNull
          : null),
  upcomingDates: upcoming,
  upcomingDatesCount: count ?? upcoming.length,
  pastDates: past,
);

/// A thread in the state the mockups show it in.
EventDiscussion aThread(
  DiscussionState state, {
  String url = '/forum/12-local-meetups/42-riverside-farmers-market',
  int replies = 2,
}) => state == DiscussionState.open
    ? EventDiscussion(
        state: state,
        url: url,
        place: 'Local meetups',
        replies: replies,
      )
    : EventDiscussion(state: state);

/// A Saturday of the weekly market.
EventDateRow aMarketDay(
  String day, {
  Reply? myReply,
  int attending = 18,
  bool cancelled = false,
}) => aMockDate(
  day,
  start: '${day}T09:00',
  end: '${day}T15:00',
  myReply: myReply,
  attending: attending,
  cancelled: cancelled,
);

/// The weekly market as its forum thread has it. With no [next] none is to come.
LiveThreadEvent aThreadEvent({
  EventDateRow? next,
  EventDateRow? last,
  bool ended = false,
  EventStatus status = EventStatus.live,
  String title = 'Riverside Farmers Market',
  String repeatText = 'Every Saturday until Apr 24, 2027',
  String? coverUrl,
  bool online = false,
}) => LiveThreadEvent(
  summary: aMockEvent(
    title: title,
    status: status,
    repeatText: repeatText,
    coverUrl: coverUrl,
    online: online,
  ),
  ended: ended,
  nextDate: next,
  lastDate: last,
);

/// Forums to post in, each `(slug, name)`, in the category [title].
ForumCategory aForumCategory(
  String title,
  List<(String, String)> forums, {
  bool canPost = true,
  bool isClosed = false,
  bool isLocked = false,
}) => ForumCategory(
  id: title.hashCode,
  title: title,
  slug: title.toLowerCase(),
  description: '',
  icon: '',
  colour: '',
  hasUnread: false,
  links: const [],
  forums: [
    for (final (slug, name) in forums)
      ForumBoard(
        id: slug.hashCode,
        title: name,
        slug: slug,
        description: '',
        topicCount: 0,
        postCount: 0,
        canPost: canPost,
        isClosed: isClosed,
        isLocked: isLocked,
      ),
  ],
);

/// The forums of the mockups.
final someForums = [
  aForumCategory('Community', const [
    ('local-meetups', 'Local meetups'),
    ('introductions', 'Introductions'),
  ]),
];
