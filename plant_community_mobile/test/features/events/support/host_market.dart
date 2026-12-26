// The mockup's weekly market with its host signed in, in the app's own router.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/widgets/event_sheets.dart';
import 'package:plant_community_mobile/features/events/widgets/host_bar.dart';
import 'package:plant_community_mobile/features/events/widgets/other_dates.dart';
import 'package:plant_community_mobile/features/forum/models/cursor_page.dart';

import 'event_builders.dart';
import 'form_app.dart';
import 'phone_matrix.dart';

const slug = 'swap-ab12cd';
const dec26 = '2026-12-26';
const jan2 = '2027-01-02';
const jan9 = '2027-01-09';

const lost = EventFailure(
  FailureKind.offline,
  'Check your connection and try again.',
);
const forbidden = EventFailure(FailureKind.refused, 'No.', status: 403);
const goneAway = EventFailure(FailureKind.gone, 'Gone.', status: 404);

EventFailure conflict(String code, [String message = 'Refused.']) =>
    EventFailure(FailureKind.refused, message, status: 409, code: code);

/// Surely did nothing, and can be tried again.
EventFailure busy(String message) =>
    EventFailure(FailureKind.rateLimited, message, status: 429);

EventDateRow saturday(
  String day, {
  String start = '09:00',
  String end = '15:00',
  String note = '',
  bool off = false,
  bool? canRestore,
  int attending = 0,
}) => aMockDate(
  day,
  start: '${day}T$start',
  end: '${day}T$end',
  note: note,
  cancelled: off,
  canRestore: canRestore ?? off,
  attending: attending,
);

/// 18 Saturdays, five of them listed; Jan 2 is off. [isOff] cancels them all,
/// [offToo] some more.
EventDetail market({
  bool isOff = false,
  Set<String> offToo = const {},
  Set<String> on = const {},
  bool canEdit = true,
  bool isRepeating = true,
  bool allDay = false,
  int people = 46,
  String? coverUrl,
  EventDateRow? first,
  EventDiscussion? discussion,
}) {
  EventDateRow date(
    String day, {
    String start = '09:00',
    String note = '',
    bool off = false,
    int attending = 0,
  }) {
    final isDateOff = isOff || off && !on.contains(day) || offToo.contains(day);
    return saturday(
      day,
      start: start,
      note: note,
      off: isDateOff,
      canRestore: isDateOff && !isOff && canEdit,
      attending: attending,
    );
  }

  final all = [
    first ?? date(dec26, note: 'Indoors today', attending: 18),
    if (isRepeating) ...[
      date(jan2, note: 'Hall closed for New Year', off: true),
      date(jan9, attending: 11),
      date('2027-01-16', start: '10:00', attending: 7),
      date('2027-01-23', attending: 4),
    ],
  ];
  return aMockEvent(
    status: isOff ? EventStatus.cancelled : EventStatus.live,
    coverUrl: coverUrl,
    allDay: allDay,
    repeat: isRepeating
        ? const EventRepeat(interval: 1, weekdays: [5], until: '2027-04-24')
        : null,
    repeatText: isRepeating ? 'Every Saturday until Apr 24, 2027' : '',
    canEdit: canEdit,
    canRestore: canEdit && isOff,
    cancelScope: canEdit && !isOff
        ? (dates: isRepeating ? 17 : 1, people: people)
        : null,
    upcoming: all,
    count: isRepeating ? 18 : 1,
    discussion: discussion,
  );
}

/// [event]'s dates as the list has them.
CursorPage<DateCard> listOf(EventDetail event) => CursorPage(
  items: [
    for (final row in event.upcomingDates)
      aMockCard(
        row.uuid,
        slug: slug,
        title: event.title,
        start: row.localStart,
        end: row.localEnd,
        note: row.note,
        cancelled: row.cancelled,
      ),
  ],
);

/// Friday, December 25, noon in Alberta.
FormApp hostApp({
  EventDetail? event,
  String username = 'riverside_market',
  String zone = 'America/Edmonton',
}) {
  final app = FormApp(
    now: DateTime.utc(2026, 12, 25, 18),
    username: username,
    zone: zone,
  );
  app.api
    ..detailResult = event ?? market()
    ..listResult = listOf(event ?? market());
  return app;
}

/// Opens the event's page, on [date], over the list.
Future<void> openHosted(
  WidgetTester tester,
  FormApp app, {
  String? date,
  TestPhone phone = usualPhone,
  double height = 2600,
}) => pumpForm(
  tester,
  app,
  form: eventPath(slug, date: date),
  phone: phone,
  height: height,
);

Finder inBar(String text) =>
    find.descendant(of: find.byType(HostBar), matching: find.text(text));

Finder inSheet(String text) =>
    find.descendant(of: find.byType(EventSheet), matching: find.text(text));

Finder inDates(String text) =>
    find.descendant(of: find.byType(OtherDates), matching: find.text(text));

final sheet = find.byType(EventSheet);

bool isPicked(WidgetTester tester, String title) => tester
    .widget<PickRow>(
      find.byWidgetPredicate((w) => w is PickRow && w.title == title),
    )
    .selected;

/// The page's list, once back on it.
Future<void> backToList(WidgetTester tester) async {
  await tester.tap(find.byType(BackButton).last);
  await settle(tester);
}

List<Object?> argsOf(FormApp app, String method) => [
  for (final call in app.api.callsTo(method)) call.args,
];
