// Changing one date of a repeating event, from its page.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/widgets/event_card.dart';
import 'package:plant_community_mobile/features/events/widgets/event_facts.dart';
import 'package:plant_community_mobile/features/events/widgets/form_fields.dart';
import 'package:plant_community_mobile/features/events/widgets/host_bar.dart';

import 'support/form_app.dart';
import 'support/host_market.dart';
import 'support/phone_matrix.dart';

const _noteLabel = 'Note for this date';
const _saveLost =
    'We couldn’t confirm that your changes were saved. Check your connection, '
    'then save again.';

Future<void> _open(WidgetTester tester) async {
  await press(tester, inBar('Edit'));
  await press(tester, inSheet('Continue'));
}

/// Picks [hour] on the clock, and AM or PM.
Future<void> _pick(
  WidgetTester tester,
  String label,
  String hour,
  String half,
) async {
  await press(tester, field(label));
  await tester.tap(find.byIcon(Icons.keyboard_outlined));
  await settle(tester);
  await tester.enterText(
    find
        .descendant(
          of: find.byType(TimePickerDialog),
          matching: find.byType(TextField),
        )
        .first,
    hour,
  );
  await tester.tap(find.text(half));
  await tester.tap(find.text('OK'));
  await settle(tester);
}

Future<void> _save(WidgetTester tester) => press(tester, inSheet('Save'));

List<Object?> _bodies(FormApp app) => [
  for (final call in app.api.callsTo('updateDate')) call.args.last,
];

/// The first date's, on the list behind the page.
Future<DateCard> _cardOnList(WidgetTester tester) async {
  await backToList(tester);
  final card = find.byWidgetPredicate(
    (w) => w is EventCard && w.card.uuid == dec26,
  );
  return tester.widget<EventCard>(card).card;
}

/// Outside the sheet.
Future<void> _tapOutside(WidgetTester tester) async {
  await tester.tapAt(const Offset(200, 20));
  await settle(tester);
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('sends only what changed, and shows it here and on the list', (
    tester,
  ) async {
    final app = hostApp();
    await openHosted(tester, app);
    app.api
      ..dateResult = saturday(dec26, start: '10:00', note: 'Bring a coat')
      ..failures['list'] = conflict('down');
    await _open(tester);
    await _pick(tester, 'Start time', '10', 'AM');
    expect(valueOf(tester, 'Start time'), '10:00 AM');
    await type(tester, _noteLabel, '  Bring a coat ');
    tester.takeAnnouncements();
    await _save(tester);
    expect(argsOf(app, 'updateDate'), [
      [
        slug,
        dec26,
        {'start_time': '10:00', 'note': 'Bring a coat'},
      ],
    ]);
    expect(sheet, findsNothing);
    const said = 'Your changes to Sat, Dec 26 are saved.';
    expect(inBar(said), findsOneWidget);
    expect(tester.takeAnnouncements().map((a) => a.message), [said]);
    final date = tester.widget<EventDateFact>(find.byType(EventDateFact));
    expect(date.time, '10:00 AM to 3:00 PM');
    expect(find.text('From the host: Bring a coat'), findsOneWidget);
    // The answer has no count of its own to take over.
    expect(find.text('18 attending'), findsOneWidget);
    final card = await _cardOnList(tester);
    expect(card.localStart, '${dec26}T10:00');
    expect(card.note, 'Bring a coat');
  });

  testWidgets('unchanged closes and claims nothing', (tester) async {
    final app = hostApp();
    await openHosted(tester, app);
    await _open(tester);
    await _save(tester);
    expect(sheet, findsNothing);
    expect(_bodies(app), isEmpty);
    expect(find.textContaining('saved'), findsNothing);
  });

  testWidgets('its times are the event’s, whatever zone the phone is in', (
    tester,
  ) async {
    final app = hostApp(zone: 'America/Toronto')
      ..api.dateResult = saturday(dec26, end: '16:00');
    await openHosted(tester, app);
    await _open(tester);
    expect(valueOf(tester, 'Start time'), '9:00 AM');
    expect(
      inSheet('Times are Edmonton, Calgary (Mountain Time).'),
      findsOneWidget,
    );
    await _pick(tester, 'End time', '4', 'PM');
    await _save(tester);
    expect(_bodies(app), [
      {'end_time': '16:00'},
    ]);
  });

  testWidgets('at home nothing is said of the zone', (tester) async {
    await openHosted(tester, hostApp());
    await _open(tester);
    expect(find.textContaining('Times are'), findsNothing);
  });

  testWidgets('an end before the start is refused, and said aloud', (
    tester,
  ) async {
    final app = hostApp();
    await openHosted(tester, app);
    await _open(tester);
    await _pick(tester, 'End time', '8', 'AM');
    tester.takeAnnouncements();
    await _save(tester);
    expect(_bodies(app), isEmpty);
    expect(inSheet('The end is before the start.'), findsOneWidget);
    expect(tester.takeAnnouncements().map((a) => a.message), [
      'The end is before the start.',
    ]);
    FormPick time(String label) => tester.widget(field(label));
    expect(time('End time').problem, 'The end is before the start.');
    expect(time('Start time').problem, isNull);
    // Another time answers it.
    await _pick(tester, 'End time', '9', 'AM');
    expect(inSheet('The end is before the start.'), findsNothing);
    await _save(tester);
    expect(inSheet('The end must be after the start.'), findsOneWidget);
  });

  testWidgets('both changed, it may go past midnight', (tester) async {
    final app = hostApp()..api.dateResult = aLateDate();
    await openHosted(tester, app);
    await _open(tester);
    await _pick(tester, 'Start time', '10', 'PM');
    await _pick(tester, 'End time', '1', 'AM');
    expect(inSheet('Ends on Sun, Dec 27.'), findsOneWidget);
    await _save(tester);
    expect(_bodies(app), [
      {'start_time': '22:00', 'end_time': '01:00'},
    ]);
  });

  testWidgets('the note is counted as the server counts', (tester) async {
    await openHosted(tester, hostApp());
    await _open(tester);
    // One to the eye, five to the server.
    const family = '👨‍👩‍👧';
    await type(tester, _noteLabel, family * 29);
    expect(textOf(tester, _noteLabel).runes, hasLength(140));
  });

  for (final (name, event) in [
    ('off', market(offToo: {dec26})),
    ('of an event that is off', market(isOff: true)),
    ('of an all-day event', market(allDay: true)),
    ('under way', market(first: aMockUnderWay())),
  ]) {
    testWidgets('a date $name has only its note', (tester) async {
      final app = hostApp(event: event)..api.dateResult = saturday(dec26);
      await openHosted(tester, app, date: dec26);
      await press(tester, inBar('Edit'));
      expect(inSheet('A short note'), findsOneWidget);
      expect(find.textContaining('Its time'), findsNothing);
      await press(tester, inSheet('Continue'));
      expect(find.byType(FormPick), findsNothing);
      expect(find.textContaining('If you change the time'), findsNothing);
      await type(tester, _noteLabel, 'Closed for snow');
      await _save(tester);
      expect(_bodies(app), [
        {'note': 'Closed for snow'},
      ]);
    });
  }

  group('a stray tap', () {
    testWidgets('closes a sheet nothing was changed in', (tester) async {
      await openHosted(tester, hostApp(), height: 852);
      await _open(tester);
      await _tapOutside(tester);
      expect(sheet, findsNothing);
    });

    testWidgets('leaves what was changed', (tester) async {
      await openHosted(tester, hostApp(), height: 852);
      await _open(tester);
      await type(tester, _noteLabel, 'Bring a coat');
      await _tapOutside(tester);
      await tester.drag(sheet, const Offset(0, 500));
      await settle(tester);
      expect(textOf(tester, _noteLabel), 'Bring a coat');
      await press(tester, inSheet('Back'));
      expect(sheet, findsNothing);
      // Nothing was sent, and nothing is kept.
      await _open(tester);
      expect(textOf(tester, _noteLabel), 'Indoors today');
    });

    testWidgets('is not the phone’s own back', (tester) async {
      final app = hostApp();
      await openHosted(tester, app, height: 852);
      final at = app.at;
      await _open(tester);
      await type(tester, _noteLabel, 'Bring a coat');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(sheet, findsNothing);
      expect(app.at, at);
      // A clock over the sheet goes first.
      await _open(tester);
      await press(tester, field('Start time'));
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(TimePickerDialog), findsNothing);
      expect(sheet, findsOneWidget);
    });
  });

  testWidgets('nothing closes it while it is sent', (tester) async {
    final app = hostApp()..api.dateResult = saturday(dec26, note: 'New');
    await openHosted(tester, app, height: 852);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    final held = app.api.hold('updateDate');
    await tester.tap(inSheet('Save'));
    await tester.tap(inSheet('Save'));
    await settle(tester);
    expect(inSheet('Saving…'), findsOneWidget);
    await _tapOutside(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(sheet, findsOneWidget);
    held.complete();
    await settle(tester);
    expect(sheet, findsNothing);
    expect(_bodies(app), hasLength(1));
  });

  testWidgets('a lost answer goes again with what it had', (tester) async {
    final app = hostApp()..api.failures['updateDate'] = lost;
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    await _save(tester);
    expect(inSheet(_saveLost), findsOneWidget);
    // It may say that by now, so the old one has to be sent.
    await type(tester, _noteLabel, 'Indoors today');
    app.api
      ..failures.clear()
      ..dateResult = saturday(dec26, note: 'Indoors today');
    await _save(tester);
    expect(_bodies(app).last, {'note': 'Indoors today'});
    expect(sheet, findsNothing);
  });

  testWidgets('left without an answer, the page is read again', (tester) async {
    final app = hostApp()..api.failures['updateDate'] = lost;
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    await _save(tester);
    // Still nothing: it is there the next time, to go again.
    app.api.failures['detail'] = lost;
    await press(tester, inSheet('Back'));
    await _open(tester);
    expect(textOf(tester, _noteLabel), 'New');
    app.api
      ..failures.clear()
      ..failures['list'] = conflict('down')
      ..detailResult = market(first: saturday(dec26, note: 'New'));
    tester.takeAnnouncements();
    await press(tester, inSheet('Back'));
    expect(find.text('From the host: New'), findsOneWidget);
    // It went through after all.
    const said = 'Your changes to Sat, Dec 26 are saved.';
    expect(inBar(said), findsOneWidget);
    expect(tester.takeAnnouncements().map((a) => a.message), [said]);
    await _open(tester);
    await _save(tester);
    expect(_bodies(app), hasLength(1));
    expect((await _cardOnList(tester)).note, 'New');
  });

  testWidgets('left without an answer, a new time is on the list too', (
    tester,
  ) async {
    final app = hostApp()..api.failures['updateDate'] = lost;
    await openHosted(tester, app);
    await _open(tester);
    await _pick(tester, 'Start time', '10', 'AM');
    await _save(tester);
    app.api
      ..failures['list'] = conflict('down')
      ..detailResult = market(first: saturday(dec26, start: '10:00'));
    await press(tester, inSheet('Back'));
    expect(inBar('Your changes to Sat, Dec 26 are saved.'), findsOneWidget);
    expect((await _cardOnList(tester)).localStart, '${dec26}T10:00');
  });

  testWidgets('one that did not go through is not said to be saved', (
    tester,
  ) async {
    final app = hostApp()..api.failures['updateDate'] = lost;
    await openHosted(tester, app);
    await _open(tester);
    await _pick(tester, 'Start time', '10', 'AM');
    await type(tester, _noteLabel, 'New');
    await _save(tester);
    // Someone else changed the note to the same.
    app.api.detailResult = market(first: saturday(dec26, note: 'New'));
    tester.takeAnnouncements();
    await press(tester, inSheet('Back'));
    expect(find.text('From the host: New'), findsOneWidget);
    expect(find.textContaining('are saved'), findsNothing);
    expect(tester.takeAnnouncements(), isEmpty);
  });

  for (final isOther in [true, false]) {
    testWidgets('refused after no answer, the first try is '
        '${isOther ? 'not said to be' : 'said to be'} saved', (tester) async {
      final app = hostApp()..api.failures['updateDate'] = lost;
      await openHosted(tester, app);
      await _open(tester);
      await type(tester, _noteLabel, 'New');
      await _save(tester);
      if (isOther) await type(tester, _noteLabel, 'Newer');
      app.api.failures['updateDate'] = const EventFailure(
        FailureKind.refused,
        'Too long.',
        status: 400,
      );
      await _save(tester);
      expect(_bodies(app).last, {'note': isOther ? 'Newer' : 'New'});

      app.api.detailResult = market(first: saturday(dec26, note: 'New'));
      tester.takeAnnouncements();
      await press(tester, inSheet('Back'));
      // The page has it either way.
      expect(find.text('From the host: New'), findsOneWidget);
      final said = isOther ? findsNothing : findsOneWidget;
      expect(inBar('Your changes to Sat, Dec 26 are saved.'), said);
      expect(tester.takeAnnouncements(), hasLength(isOther ? 0 : 1));
      // What is there is known now, so nothing is left to send.
      await _open(tester);
      expect(textOf(tester, _noteLabel), 'New');
      await _save(tester);
      expect(_bodies(app), hasLength(2));
    });
  }

  testWidgets('left without an answer, a date taken off goes', (tester) async {
    final app = hostApp()..api.failures['updateDate'] = lost;
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    await _save(tester);
    app.api
      ..failures['list'] = conflict('down')
      ..detailResult = aHostedEvent(slug: slug, dates: [saturday(jan9)]);
    await press(tester, inSheet('Back'));
    expect(
      tester.widget<EventDateFact>(find.byType(EventDateFact)).title,
      'Saturday, January 9, 2027',
    );
    expect(find.textContaining('are saved'), findsNothing);
    await backToList(tester);
    expect(
      find.byWidgetPredicate((w) => w is EventCard && w.card.uuid == dec26),
      findsNothing,
    );
  });

  testWidgets('without the right to manage, the bar goes', (tester) async {
    final app = hostApp()..api.failures['updateDate'] = forbidden;
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    app.api.detailResult = market(canEdit: false);
    await _save(tester);
    expect(inSheet('You can’t edit this event any more.'), findsOneWidget);
    await press(tester, inSheet('Back'));
    expect(sheet, findsNothing);
    expect(find.byType(HostBar), findsNothing);
  });

  testWidgets('left by a new sign-in without an answer, all is quiet', (
    tester,
  ) async {
    final app = hostApp()..api.failures['updateDate'] = lost;
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    await _save(tester);
    app.signIn('ben');
    await settle(tester);
    expect(sheet, findsNothing);
    expect(tester.takeException(), isNull);
    expect(find.text('From the host: Indoors today'), findsOneWidget);
  });

  testWidgets('a refused time is said at its input', (tester) async {
    final app = hostApp()
      ..api.failures['updateDate'] = const EventFailure(
        FailureKind.refused,
        'Pick a time to come.',
        status: 400,
        code: 'in_past',
        fields: {'start_time': 'Pick a time to come.'},
      );
    await openHosted(tester, app);
    await _open(tester);
    await _pick(tester, 'Start time', '7', 'AM');
    await _save(tester);
    expect(
      tester.widget<FormPick>(field('Start time')).problem,
      'Pick a time to come.',
    );
    expect(inSheet('Pick a time to come.'), findsOneWidget);
  });

  testWidgets('a date found off keeps its note, and the page follows', (
    tester,
  ) async {
    final app = hostApp()
      ..api.failures['updateDate'] = conflict(
        'date_cancelled',
        'This date is cancelled.',
      );
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    app.api
      ..failures['list'] = conflict('down')
      ..detailResult = market(first: saturday(dec26, note: 'Snow', off: true));
    await _save(tester);
    expect(inSheet('This date is cancelled.'), findsOneWidget);
    expect(find.byType(FormPick), findsNothing);
    expect(textOf(tester, _noteLabel), 'New');
    app.api.failures.remove('updateDate');
    app.api.dateResult = saturday(dec26, note: 'New', off: true);
    await _save(tester);
    expect(_bodies(app).last, {'note': 'New'});
    expect(find.text('This date is cancelled'), findsOneWidget);
    expect((await _cardOnList(tester)).cancelled, isTrue);
  });

  testWidgets('a date found off is off on the list, saved or not', (
    tester,
  ) async {
    final app = hostApp()
      ..api.failures['updateDate'] = conflict('date_cancelled');
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    app.api
      ..failures['list'] = conflict('down')
      ..detailResult = market(first: saturday(dec26, note: 'Snow', off: true));
    await _save(tester);
    await press(tester, inSheet('Back'));
    final card = await _cardOnList(tester);
    expect(card.cancelled, isTrue);
    expect(card.note, 'Snow');
  });

  testWidgets('a date taken off meanwhile is said, on the next one', (
    tester,
  ) async {
    final app = hostApp();
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    // Without an answer to give, the fake finds no such date.
    app.api.detailResult = aHostedEvent(slug: slug, dates: [saturday(jan9)]);
    await _save(tester);
    expect(sheet, findsNothing);
    expect(
      inBar('That date was taken off, so nothing was saved.'),
      findsOneWidget,
    );
    expect(
      tester.widget<EventDateFact>(find.byType(EventDateFact)).title,
      'Saturday, January 9, 2027',
    );
  });

  testWidgets('an answer after another member signs in is ignored', (
    tester,
  ) async {
    final app = hostApp()..api.dateResult = saturday(dec26, note: 'New');
    await openHosted(tester, app);
    await _open(tester);
    await type(tester, _noteLabel, 'New');
    final held = app.api.hold('updateDate');
    await _save(tester);
    app.signIn('ben');
    await settle(tester);
    expect(sheet, findsNothing);
    held.complete();
    await settle(tester);
    expect(find.text('From the host: Indoors today'), findsOneWidget);
    expect(find.textContaining('are saved'), findsNothing);
  });

  testWidgets('an error fits a small phone with large text', (tester) async {
    for (final phone in testPhones) {
      final app = hostApp()..api.failures['updateDate'] = lost;
      await openHosted(tester, app, phone: phone, height: 1500);
      await _open(tester);
      await type(tester, _noteLabel, 'New');
      await _save(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull, reason: phoneName(phone));
      await expectAccessible(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}

EventDateRow aLateDate() => saturday(dec26, start: '22:00', end: '23:00');

/// Since an hour before noon on the day the page is read.
EventDateRow aMockUnderWay() => EventDateRow(
  uuid: dec26,
  startsAt: DateTime.utc(2026, 12, 25, 17),
  endsAt: DateTime.utc(2026, 12, 25, 21),
  localStart: '2026-12-25T11:00',
  localEnd: '2026-12-25T15:00',
  localDate: '2026-12-25',
);
