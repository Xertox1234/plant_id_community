/// Events API shapes. Field names follow the backend serializers
/// (backend/packages/wagtail_events/wagtail_events/api/serializers.py).
///
/// Parsing never throws: a missing or unexpected value reads as empty.
library;

import 'package:flutter/foundation.dart' show immutable;

enum Reply {
  attending('attending'),
  notAttending('not_attending');

  const Reply(this.apiValue);
  final String apiValue;

  static Reply? fromApi(Object? value) =>
      values.where((r) => r.apiValue == value).firstOrNull;
}

/// The names are the API's `when` values.
enum EventsWhen { upcoming, past }

/// The names are the API's `mine` values.
enum MineFilter { attending, hosting }

enum ReportReason {
  spam('spam'),
  wrongInfo('wrong_info'),
  unsafe('unsafe'),
  other('other');

  const ReportReason(this.apiValue);
  final String apiValue;
}

enum EventStatus { live, cancelled }

/// The viewer's state of an event's forum thread.
enum DiscussionState { open, available, pending, hidden }

typedef ReplyResult = ({int attendingCount, Reply? myReply});

/// What cancelling an event would reach.
typedef CancelScope = ({int dates, int people});

@immutable
class EventFilters {
  const EventFilters({
    this.when = EventsWhen.upcoming,
    this.category,
    this.city,
    this.mine,
  });

  final EventsWhen when;

  /// A category's slug.
  final String? category;

  /// A city's [EventCity.key].
  final String? city;
  final MineFilter? mine;

  @override
  bool operator ==(Object other) =>
      other is EventFilters &&
      other.when == when &&
      other.category == category &&
      other.city == city &&
      other.mine == mine;

  @override
  int get hashCode => Object.hash(when, category, city, mine);
}

@immutable
class EventCategory {
  const EventCategory({required this.slug, required this.name});

  factory EventCategory.fromJson(Map<String, dynamic> json) =>
      EventCategory(slug: _str(json['slug']), name: _str(json['name']));

  final String slug;
  final String name;
}

/// A member as other people see them: never a first or last name.
@immutable
class MemberCard {
  const MemberCard({required this.username, this.avatarUrl});

  factory MemberCard.fromJson(Map<String, dynamic> json) => MemberCard(
    username: _str(json['username']),
    avatarUrl: _strOrNull(json['avatar_url']),
  );

  final String username;
  final String? avatarUrl;
}

/// One date of an event.
@immutable
class EventDateRow {
  const EventDateRow({
    required this.uuid,
    required this.startsAt,
    required this.endsAt,
    required this.localStart,
    required this.localEnd,
    required this.localDate,
    this.cancelled = false,
    this.note = '',
    this.attendingCount = 0,
    this.myReply,
    this.canRestore,
  });

  factory EventDateRow.fromJson(Map<String, dynamic> json) => EventDateRow(
    uuid: _str(json['uuid']),
    startsAt: _instant(json['starts_at']),
    endsAt: _instant(json['ends_at']),
    localStart: _str(json['local_start']),
    localEnd: _str(json['local_end']),
    localDate: _str(json['local_date']),
    cancelled: _bool(json['cancelled']),
    note: _str(json['note']),
    attendingCount: _int(json['attending_count']),
    myReply: Reply.fromApi(json['my_reply']),
    canRestore: json['can_restore'] is bool
        ? json['can_restore'] as bool
        : null,
  );

  final String uuid;

  /// Instants, in UTC.
  final DateTime startsAt;
  final DateTime endsAt;

  /// Wall time in the event's zone, "2026-12-26T09:00". An all-day event ends
  /// at midnight after its last day.
  final String localStart;
  final String localEnd;

  /// The day in the event's schedule, "2026-12-26".
  final String localDate;
  final bool cancelled;
  final String note;
  final int attendingCount;
  final Reply? myReply;

  /// Sent on an event's page; in a list, only for one event's dates.
  final bool? canRestore;

  EventDateRow copyWith({
    DateTime? startsAt,
    DateTime? endsAt,
    String? localStart,
    String? localEnd,
    bool? cancelled,
    String? note,
    int? attendingCount,
    Reply? myReply,
    bool clearMyReply = false,
    bool? canRestore,
  }) => EventDateRow(
    uuid: uuid,
    startsAt: startsAt ?? this.startsAt,
    endsAt: endsAt ?? this.endsAt,
    localStart: localStart ?? this.localStart,
    localEnd: localEnd ?? this.localEnd,
    localDate: localDate,
    cancelled: cancelled ?? this.cancelled,
    note: note ?? this.note,
    attendingCount: attendingCount ?? this.attendingCount,
    myReply: clearMyReply ? null : myReply ?? this.myReply,
    canRestore: canRestore ?? this.canRestore,
  );
}

/// One row of the list: a date, with its event.
class DateCard extends EventDateRow {
  const DateCard({
    required super.uuid,
    required super.startsAt,
    required super.endsAt,
    required super.localStart,
    required super.localEnd,
    required super.localDate,
    super.cancelled,
    super.note,
    super.attendingCount,
    super.myReply,
    super.canRestore,
    required this.event,
  });

  DateCard._of(EventDateRow row, this.event)
    : super(
        uuid: row.uuid,
        startsAt: row.startsAt,
        endsAt: row.endsAt,
        localStart: row.localStart,
        localEnd: row.localEnd,
        localDate: row.localDate,
        cancelled: row.cancelled,
        note: row.note,
        attendingCount: row.attendingCount,
        myReply: row.myReply,
        canRestore: row.canRestore,
      );

  factory DateCard.fromJson(Map<String, dynamic> json) => DateCard._of(
    EventDateRow.fromJson(json),
    EventSummary.fromJson(_map(json['event'])),
  );

  final EventSummary event;

  @override
  DateCard copyWith({
    DateTime? startsAt,
    DateTime? endsAt,
    String? localStart,
    String? localEnd,
    bool? cancelled,
    String? note,
    int? attendingCount,
    Reply? myReply,
    bool clearMyReply = false,
    bool? canRestore,
    EventSummary? event,
  }) => DateCard._of(
    super.copyWith(
      startsAt: startsAt,
      endsAt: endsAt,
      localStart: localStart,
      localEnd: localEnd,
      cancelled: cancelled,
      note: note,
      attendingCount: attendingCount,
      myReply: myReply,
      clearMyReply: clearMyReply,
      canRestore: canRestore,
    ),
    event ?? this.event,
  );
}

/// What every date of an event has in common.
@immutable
class EventSummary {
  const EventSummary({
    required this.slug,
    required this.title,
    this.coverUrl,
    required this.category,
    this.venueName = '',
    this.city = '',
    this.region = '',
    this.country = '',
    this.isOnline = false,
    required this.timezone,
    this.allDay = false,
    this.status = EventStatus.live,
    this.repeatText = '',
    required this.host,
  });

  factory EventSummary.fromJson(Map<String, dynamic> json) => EventSummary(
    slug: _str(json['slug']),
    title: _str(json['title']),
    coverUrl: _strOrNull(json['cover_url']),
    category: EventCategory.fromJson(_map(json['category'])),
    venueName: _str(json['venue_name']),
    city: _str(json['city']),
    region: _str(json['region']),
    country: _str(json['country']),
    isOnline: _bool(json['is_online']),
    timezone: _str(json['timezone']),
    allDay: _bool(json['all_day']),
    status: json['status'] == 'cancelled'
        ? EventStatus.cancelled
        : EventStatus.live,
    repeatText: _str(json['repeat_text']),
    host: MemberCard.fromJson(_map(json['host'])),
  );

  final String slug;
  final String title;
  final String? coverUrl;
  final EventCategory category;
  final String venueName;
  final String city;
  final String region;
  final String country;

  /// Online only: there is no place to travel to.
  final bool isOnline;

  /// An IANA zone name.
  final String timezone;
  final bool allDay;
  final EventStatus status;

  /// "Every Saturday until Oct 30, 2027", or empty.
  final String repeatText;
  final MemberCard host;

  EventSummary copyWith({
    String? coverUrl,
    bool clearCoverUrl = false,
    EventStatus? status,
  }) => EventSummary(
    slug: slug,
    title: title,
    coverUrl: clearCoverUrl ? null : coverUrl ?? this.coverUrl,
    category: category,
    venueName: venueName,
    city: city,
    region: region,
    country: country,
    isOnline: isOnline,
    timezone: timezone,
    allDay: allDay,
    status: status ?? this.status,
    repeatText: repeatText,
    host: host,
  );
}

@immutable
class EventRepeat {
  const EventRepeat({
    required this.interval,
    required this.weekdays,
    required this.until,
  });

  factory EventRepeat.fromJson(Map<String, dynamic> json) => EventRepeat(
    interval: _int(json['interval']),
    weekdays: json['weekdays'] is List
        ? List.unmodifiable((json['weekdays'] as List).whereType<int>())
        : const [],
    until: _str(json['until']),
  );

  /// Every 1 or 2 weeks.
  final int interval;

  /// Monday is 0.
  final List<int> weekdays;
  final String until;
}

/// The event's forum thread. [url], [place] and [replies] come only with
/// [DiscussionState.open]; the other states are told to the host alone.
@immutable
class EventDiscussion {
  const EventDiscussion({
    required this.state,
    this.url,
    this.place,
    this.replies,
  });

  /// Null for no discussion, or one in a state this build does not know.
  static EventDiscussion? fromJson(Object? value) {
    final json = _map(value);
    final state = DiscussionState.values
        .where((s) => s.name == json['state'])
        .firstOrNull;
    if (state == null) return null;
    return EventDiscussion(
      state: state,
      url: _strOrNull(json['url']),
      place: _strOrNull(json['place']),
      replies: json['replies'] is int ? json['replies'] as int : null,
    );
  }

  final DiscussionState state;
  final String? url;
  final String? place;
  final int? replies;

  static final _topic = RegExp(r'^/forum/[^/]+/(\d+)-[^/]*/?$');

  /// The topic at [url], `/forum/<board>/<id>-<slug>`, which the app opens by
  /// its number. Null for an address of any other form.
  int? get topicId {
    final id = int.tryParse(_topic.firstMatch(url ?? '')?[1] ?? '');
    return id == null || id < 1 ? null : id;
  }
}

/// An event's page.
class EventDetail extends EventSummary {
  const EventDetail({
    required super.slug,
    required super.title,
    super.coverUrl,
    required super.category,
    super.venueName,
    super.city,
    super.region,
    super.country,
    super.isOnline,
    required super.timezone,
    super.allDay,
    super.status,
    super.repeatText,
    required super.host,
    this.address = '',
    this.description = '',
    this.onlineUrl = '',
    this.externalUrl = '',
    this.repeat,
    required this.startDate,
    this.startTime,
    required this.endDate,
    this.endTime,
    this.canEdit = false,
    this.canRestore = false,
    this.cancelScope,
    this.hasReported = false,
    this.nextDate,
    this.upcomingDates = const [],
    this.upcomingDatesCount = 0,
    this.pastDates = const [],
    this.discussion,
  });

  factory EventDetail.fromJson(Map<String, dynamic> json) {
    final summary = EventSummary.fromJson(json);
    final scope = json['cancel_scope'];
    final next = json['next_date'];
    return EventDetail(
      slug: summary.slug,
      title: summary.title,
      coverUrl: summary.coverUrl,
      category: summary.category,
      venueName: summary.venueName,
      city: summary.city,
      region: summary.region,
      country: summary.country,
      isOnline: summary.isOnline,
      timezone: summary.timezone,
      allDay: summary.allDay,
      status: summary.status,
      repeatText: summary.repeatText,
      host: summary.host,
      address: _str(json['address']),
      description: _str(json['description']),
      onlineUrl: _str(json['online_url']),
      externalUrl: _str(json['external_url']),
      repeat: json['repeat'] is Map
          ? EventRepeat.fromJson(_map(json['repeat']))
          : null,
      startDate: _str(json['start_date']),
      startTime: _strOrNull(json['start_time']),
      endDate: _str(json['end_date']),
      endTime: _strOrNull(json['end_time']),
      canEdit: _bool(json['can_edit']),
      canRestore: _bool(json['can_restore']),
      cancelScope: scope is Map
          ? (dates: _int(scope['dates']), people: _int(scope['people']))
          : null,
      hasReported: _bool(json['has_reported']),
      nextDate: next is Map ? EventDateRow.fromJson(_map(next)) : null,
      upcomingDates: _list(json['upcoming_dates'], EventDateRow.fromJson),
      upcomingDatesCount: _int(json['upcoming_dates_count']),
      pastDates: _list(json['past_dates'], EventDateRow.fromJson),
      discussion: EventDiscussion.fromJson(json['discussion']),
    );
  }

  final String address;
  final String description;
  final String onlineUrl;
  final String externalUrl;
  final EventRepeat? repeat;

  /// The form's values: the event's own start and end. The times are "09:00",
  /// and null for an all-day event, whose [endDate] is its last day.
  final String startDate;
  final String? startTime;
  final String endDate;
  final String? endTime;
  final bool canEdit;
  final bool canRestore;

  /// Null unless the viewer may cancel.
  final CancelScope? cancelScope;
  final bool hasReported;
  final EventDateRow? nextDate;

  /// The first 60; [upcomingDatesCount] has the full number.
  final List<EventDateRow> upcomingDates;
  final int upcomingDatesCount;

  /// The last 10, newest first.
  final List<EventDateRow> pastDates;

  /// Null when there is no thread and this viewer cannot start one.
  final EventDiscussion? discussion;

  @override
  EventDetail copyWith({
    String? coverUrl,
    bool clearCoverUrl = false,
    EventStatus? status,
    bool? hasReported,
    EventDateRow? nextDate,
    bool clearNextDate = false,
    List<EventDateRow>? upcomingDates,
    int? upcomingDatesCount,
    List<EventDateRow>? pastDates,
    EventDiscussion? discussion,
    bool clearDiscussion = false,
  }) => EventDetail(
    slug: slug,
    title: title,
    coverUrl: clearCoverUrl ? null : coverUrl ?? this.coverUrl,
    category: category,
    venueName: venueName,
    city: city,
    region: region,
    country: country,
    isOnline: isOnline,
    timezone: timezone,
    allDay: allDay,
    status: status ?? this.status,
    repeatText: repeatText,
    host: host,
    address: address,
    description: description,
    onlineUrl: onlineUrl,
    externalUrl: externalUrl,
    repeat: repeat,
    startDate: startDate,
    startTime: startTime,
    endDate: endDate,
    endTime: endTime,
    canEdit: canEdit,
    canRestore: canRestore,
    cancelScope: cancelScope,
    hasReported: hasReported ?? this.hasReported,
    nextDate: clearNextDate ? null : nextDate ?? this.nextDate,
    upcomingDates: upcomingDates ?? this.upcomingDates,
    upcomingDatesCount: upcomingDatesCount ?? this.upcomingDatesCount,
    pastDates: pastDates ?? this.pastDates,
    discussion: clearDiscussion ? null : discussion ?? this.discussion,
  );
}

@immutable
class EventRegion {
  const EventRegion({required this.code, required this.name});

  factory EventRegion.fromJson(Map<String, dynamic> json) =>
      EventRegion(code: _str(json['code']), name: _str(json['name']));

  final String code;
  final String name;
}

@immutable
class EventCountry {
  const EventCountry({
    required this.code,
    required this.name,
    this.regions = const [],
  });

  factory EventCountry.fromJson(Map<String, dynamic> json) => EventCountry(
    code: _str(json['code']),
    name: _str(json['name']),
    regions: _list(json['regions'], EventRegion.fromJson),
  );

  final String code;
  final String name;
  final List<EventRegion> regions;
}

@immutable
class EventCity {
  const EventCity({required this.key, required this.label});

  factory EventCity.fromJson(Map<String, dynamic> json) =>
      EventCity(key: _str(json['key']), label: _str(json['label']));

  /// The `city` filter's value. Cities can share a name, so never filter by
  /// [label].
  final String key;
  final String label;
}

/// The list's filters and the form's choices, for this viewer.
@immutable
class EventOptions {
  const EventOptions({
    this.canCreate = false,
    this.hasHosted = false,
    this.categories = const [],
    this.countries = const [],
    this.cities = const [],
  });

  factory EventOptions.fromJson(Map<String, dynamic> json) => EventOptions(
    canCreate: _bool(json['can_create']),
    hasHosted: _bool(json['has_hosted']),
    categories: _list(json['categories'], EventCategory.fromJson),
    countries: _list(json['countries'], EventCountry.fromJson),
    cities: _list(json['cities'], EventCity.fromJson),
  );

  final bool canCreate;
  final bool hasHosted;
  final List<EventCategory> categories;
  final List<EventCountry> countries;
  final List<EventCity> cities;
}

String _str(Object? value) => value is String ? value : '';

/// An empty string reads as absent.
String? _strOrNull(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

int _int(Object? value) => value is int ? value : 0;

bool _bool(Object? value) => value == true;

DateTime _instant(Object? value) =>
    DateTime.tryParse(_str(value))?.toUtc() ??
    DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

Map<String, dynamic> _map(Object? value) =>
    value is Map<String, dynamic> ? value : const {};

List<T> _list<T>(Object? value, T Function(Map<String, dynamic>) fromJson) =>
    value is List
    ? List.unmodifiable(value.whereType<Map<String, dynamic>>().map(fromJson))
    : const [];
