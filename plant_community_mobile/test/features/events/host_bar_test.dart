// What the host sees and does on their event's page.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/providers/host_news.dart';
import 'package:plant_community_mobile/features/events/screens/event_form_screen.dart';
import 'package:plant_community_mobile/features/events/services/event_photos.dart';
import 'package:plant_community_mobile/features/events/widgets/event_card.dart';
import 'package:plant_community_mobile/features/events/widgets/event_cover.dart';
import 'package:plant_community_mobile/features/events/widgets/event_facts.dart';
import 'package:plant_community_mobile/features/events/widgets/form_fields.dart';
import 'package:plant_community_mobile/features/events/widgets/host_bar.dart';
import 'package:plant_community_mobile/features/events/widgets/other_dates.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_card.dart';
import 'package:plant_community_mobile/shared/widgets/canopy_accents.dart';
import 'package:plant_community_mobile/shared/widgets/clay_button.dart';

import 'support/form_app.dart';
import 'support/host_market.dart';
import 'support/phone_matrix.dart';

const _cancelAll =
    'All 17 upcoming dates are cancelled, and the 46 people attending are told '
    'by push and email. The page stays up, marked as cancelled.';

Finder _inCard(String text) =>
    find.descendant(of: find.byType(ReplyCard), matching: find.text(text));

String _day(WidgetTester tester) =>
    tester.widget<EventDateFact>(find.byType(EventDateFact)).title;

Future<void> _askWhole(WidgetTester tester) async {
  await press(tester, inBar('Cancel event'));
  await press(tester, inSheet('The whole event'));
  await press(tester, inSheet('Continue'));
}

Future<void> _askDate(WidgetTester tester) async {
  await press(tester, inBar('Cancel event'));
  await press(tester, inSheet('Continue'));
}

void main() {
  setUpAll(loadAppFonts);

  group('the mockups', () {
    testWidgets('host', (tester) async {
      await openHosted(tester, hostApp());
      expect(inBar('You’re hosting this event'), findsOneWidget);
      expect(inBar('Edit'), findsOneWidget);
      expect(inBar('Cancel event'), findsOneWidget);
      expect(inBar('Put it back on'), findsNothing);
      // The host has nothing to report.
      expect(find.byTooltip('More'), findsNothing);
      expect(
        tester.getTopLeft(find.byType(HostBar)).dy,
        lessThan(tester.getTopLeft(find.byType(EventCover)).dy),
      );
      expect(inDates('Put it back on'), findsOneWidget);
    });

    testWidgets('host-edit', (tester) async {
      await openHosted(tester, hostApp());
      await press(tester, inBar('Edit'));
      expect(inSheet('What do you want to change?'), findsOneWidget);
      expect(isPicked(tester, 'Only Sat, Dec 26'), isTrue);
      expect(inSheet('Its time, or a short note'), findsOneWidget);
      expect(isPicked(tester, 'All upcoming dates'), isFalse);
      expect(
        inSheet('Anything, including the place and the schedule'),
        findsOneWidget,
      );
      await press(tester, inSheet('Back'));
      expect(sheet, findsNothing);
    });

    testWidgets('host-date', (tester) async {
      await openHosted(tester, hostApp());
      await press(tester, inBar('Edit'));
      await press(tester, inSheet('Continue'));
      expect(inSheet('Edit Sat, Dec 26'), findsOneWidget);
      expect(valueOf(tester, 'Start time'), '9:00 AM');
      expect(valueOf(tester, 'End time'), '3:00 PM');
      expect(textOf(tester, 'Note for this date'), 'Indoors today');
      expect(
        inSheet(
          'Shows on the list and the event page, for example “Indoors today”.',
        ),
        findsOneWidget,
      );
      expect(
        inSheet('If you change the time, anyone attending this date is told.'),
        findsOneWidget,
      );
      expect(inSheet('Save'), findsOneWidget);
      expect(inSheet('Back'), findsOneWidget);
    });

    testWidgets('host-cancel', (tester) async {
      await openHosted(tester, hostApp());
      await press(tester, inBar('Cancel event'));
      expect(inSheet('What do you want to cancel?'), findsOneWidget);
      expect(isPicked(tester, 'Only Sat, Dec 26'), isTrue);
      expect(
        inSheet('Anyone attending is told. The other dates stay on.'),
        findsOneWidget,
      );
      expect(isPicked(tester, 'The whole event'), isFalse);
      expect(
        inSheet('All 17 upcoming dates, 46 people attending'),
        findsOneWidget,
      );
    });

    testWidgets('host-confirm', (tester) async {
      final app = hostApp()..api.actionResult = market(isOff: true);
      await openHosted(tester, app);
      await _askWhole(tester);
      expect(inSheet('Cancel Riverside Farmers Market?'), findsOneWidget);
      expect(inSheet(_cancelAll), findsOneWidget);
      await press(tester, inSheet('Keep event'));
      expect(sheet, findsNothing);
      expect(app.api.callsTo('cancel'), isEmpty);
    });

    testWidgets('host-off', (tester) async {
      await openHosted(tester, hostApp(event: market(isOff: true)));
      expect(inBar('Edit'), findsOneWidget);
      expect(inBar('Put it back on'), findsOneWidget);
      expect(inBar('Cancel event'), findsNothing);
      expect(_inCard('This event is cancelled'), findsOneWidget);
      expect(
        _inCard('Anyone who was attending has been told.'),
        findsOneWidget,
      );
      expect(
        _inCard('You can still edit the page, for example to say why.'),
        findsOneWidget,
      );
      // The whole event comes back first.
      expect(inDates('Put it back on'), findsNothing);
    });

    testWidgets('host-back', (tester) async {
      final app = hostApp(event: market(isOff: true));
      app.api.actionResult = market();
      await openHosted(tester, app);
      await press(tester, inBar('Put it back on'));
      expect(inSheet('Put Riverside Farmers Market back on?'), findsOneWidget);
      expect(
        inSheet(
          'Its upcoming dates return, except any cancelled on their own, and '
          'anyone attending is told.',
        ),
        findsOneWidget,
      );
      expect(inSheet('Keep it off'), findsOneWidget);
      await press(tester, inSheet('Put it back on'));
      expect(argsOf(app, 'restore'), [
        [slug],
      ]);
      expect(
        inBar(
          'Riverside Farmers Market is back on. Dates cancelled on their own '
          'are still off.',
        ),
        findsOneWidget,
      );
      expect(inBar('Cancel event'), findsOneWidget);
      expect(_inCard('Will you be there?'), findsOneWidget);
    });
  });

  testWidgets('put_it_back_on_fits_at_320_and_200_percent', (tester) async {
    for (final phone in testPhones) {
      final app = hostApp();
      app.api.actionResult = market(on: {jan2});
      await openHosted(tester, app, phone: phone, height: 5000);
      final button = find.descendant(
        of: find.byType(OtherDates),
        matching: find.widgetWithText(ClayButton, 'Put it back on'),
      );
      final box = tester.getRect(button);
      final card = tester.getRect(
        find.descendant(
          of: find.byType(OtherDates),
          matching: find.byType(CanopyGroupedCard),
        ),
      );
      final reason = phoneName(phone);
      expect(box.height, greaterThanOrEqualTo(48), reason: reason);
      expect(box.left - card.left, inInclusiveRange(16, 18), reason: reason);
      expect(card.right - box.right, inInclusiveRange(16, 18), reason: reason);
      expect(
        box.top,
        greaterThan(tester.getRect(inDates('Hall closed for New Year')).bottom),
        reason: reason,
      );
      expect(tester.takeException(), isNull, reason: reason);
      // One tap asks, for that date and not the one on the page.
      await press(tester, button);
      expect(inSheet('Put Sat, Jan 2, 2027 back on?'), findsOneWidget);
      await press(tester, inSheet('Put it back on'));
      expect(argsOf(app, 'restoreDate'), [
        [slug, jan2],
      ], reason: reason);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('a_one_off_event_skips_the_choice', (tester) async {
    final app = hostApp(event: market(isRepeating: false, people: 18));
    app.api.actionResult = market(isRepeating: false, isOff: true);
    await openHosted(tester, app);
    await press(tester, inBar('Cancel event'));
    expect(inSheet('Cancel Riverside Farmers Market?'), findsOneWidget);
    expect(
      inSheet(
        'The 18 people attending are told by push and email. The page stays '
        'up, marked as cancelled.',
      ),
      findsOneWidget,
    );
    await press(tester, inSheet('Cancel event'));
    expect(app.api.callsTo('cancel'), hasLength(1));
    expect(app.api.callsTo('cancelDate'), isEmpty);
    expect(inBar('Riverside Farmers Market is cancelled.'), findsOneWidget);
    await press(tester, inBar('Edit'));
    expect(find.byType(EventFormScreen), findsOneWidget);
  });

  testWidgets('cancelling_a_date_shows_on_the_list', (tester) async {
    final app = hostApp();
    await openHosted(tester, app);
    app.api
      ..actionResult = market(offToo: {dec26})
      ..failures['list'] = conflict('down');
    await _askDate(tester);
    expect(inSheet('Cancel Sat, Dec 26?'), findsOneWidget);
    expect(
      inSheet(
        'Anyone attending is told by push and email. The other dates stay on.',
      ),
      findsOneWidget,
    );
    // Only for what comes back on.
    expect(find.textContaining('stays on the page'), findsNothing);
    expect(inSheet('Keep date'), findsOneWidget);
    tester.takeAnnouncements();
    await press(tester, inSheet('Cancel date'));
    expect(argsOf(app, 'cancelDate'), [
      [slug, dec26],
    ]);
    // The page stays on that date, says so aloud, and offers the way back.
    expect(sheet, findsNothing);
    expect(inBar('Sat, Dec 26 is cancelled.'), findsOneWidget);
    expect(tester.takeAnnouncements().map((a) => a.message), [
      'Sat, Dec 26 is cancelled.',
    ]);
    expect(_day(tester), 'Saturday, December 26');
    expect(_inCard('This date is cancelled'), findsOneWidget);
    expect(
      _inCard('The next one is on Saturday, January 9, 2027.'),
      findsOneWidget,
    );
    expect(_inCard('Put it back on'), findsOneWidget);
    // By its date to a screen reader, as in the list of dates.
    expect(
      find.descendant(
        of: find.byType(ReplyCard),
        matching: find.bySemanticsLabel(
          'Put it back on: Saturday, December 26',
        ),
      ),
      findsOneWidget,
    );
    await backToList(tester);
    final card = find.byWidgetPredicate(
      (w) => w is EventCard && w.card.uuid == dec26,
    );
    expect(
      find.descendant(of: card, matching: find.text('Cancelled')),
      findsOneWidget,
    );
  });

  testWidgets('an_unconfirmed_cancel_reloads_first', (tester) async {
    final app = hostApp()..api.failures['cancel'] = lost;
    await openHosted(tester, app);
    app.api.calls.clear();
    // It had gone through all the same.
    app.api.detailResult = market(isOff: true);
    final reload = app.api.hold('detail');
    await _askWhole(tester);
    await press(tester, inSheet('Cancel event'));
    expect(argsOf(app, 'detail'), [
      [slug, dec26],
    ]);
    // Nothing is said, and nothing can be pressed, until it is known.
    expect(sheet, findsOneWidget);
    expect(find.textContaining('confirm'), findsNothing);
    expect(find.textContaining('is cancelled.'), findsNothing);
    reload.complete();
    await settle(tester);
    expect(sheet, findsNothing);
    expect(inBar('Riverside Farmers Market is cancelled.'), findsOneWidget);
    expect(app.api.callsTo('cancel'), hasLength(1));
  });

  testWidgets('losing_the_right_to_manage_says_so', (tester) async {
    final app = hostApp()..api.failures['cancel'] = forbidden;
    await openHosted(tester, app);
    app.api.detailResult = market(canEdit: false);
    await _askWhole(tester);
    tester.takeAnnouncements();
    await press(tester, inSheet('Cancel event'));
    const said = 'You can’t manage this event any more.';
    expect(sheet, findsNothing);
    expect(find.text(said), findsOneWidget);
    expect(tester.takeAnnouncements().map((a) => a.message), [said]);
    expect(find.byType(HostBar), findsNothing);
    expect(find.text('Put it back on'), findsNothing);
  });

  testWidgets('staff_are_not_called_the_host', (tester) async {
    await openHosted(tester, hostApp(username: 'a_moderator'));
    expect(find.text('You’re hosting this event'), findsNothing);
    expect(inBar('Edit'), findsOneWidget);
    expect(find.byTooltip('More'), findsOneWidget);
    await press(tester, inBar('Cancel event'));
    // How many attend is for the host.
    expect(
      inSheet('All 17 upcoming dates. Anyone attending is told.'),
      findsOneWidget,
    );
    await press(tester, inSheet('Continue'));
    expect(find.textContaining('stays on the page'), findsNothing);
  });

  testWidgets('a host’s answer that makes no sense leaves the sheet usable', (
    tester,
  ) async {
    final app = hostApp()..api.failures['cancel'] = lost;
    await openHosted(tester, app);
    app.api.failures['detail'] = const FormatException();
    await _askWhole(tester);
    await press(tester, inSheet('Cancel event'));
    expect(
      inSheet(
        'We couldn’t confirm that it’s cancelled. Check your connection, then '
        'try again.',
      ),
      findsOneWidget,
    );
    await press(tester, inSheet('Keep event'));
    expect(sheet, findsNothing);
  });

  testWidgets('a member sees none of it', (tester) async {
    await openHosted(
      tester,
      hostApp(event: market(canEdit: false), username: 'mossy_window'),
    );
    expect(find.byType(HostBar), findsNothing);
    expect(find.text('Put it back on'), findsNothing);
  });

  testWidgets('an event that is over can only be edited', (tester) async {
    final app = hostApp();
    final event = market();
    app.api.detailResult = EventDetail(
      slug: slug,
      title: event.title,
      category: event.category,
      timezone: event.timezone,
      host: event.host,
      repeat: event.repeat,
      startDate: '2026-12-19',
      endDate: '2026-12-19',
      canEdit: true,
      pastDates: [saturday('2026-12-19')],
    );
    await openHosted(tester, app);
    expect(inBar('Cancel event'), findsNothing);
    expect(inBar('Put it back on'), findsNothing);
    await press(tester, inBar('Edit'));
    expect(sheet, findsNothing);
    expect(find.byType(EventFormScreen), findsOneWidget);
  });

  testWidgets('edit opens the form, and saving comes back here', (
    tester,
  ) async {
    final event = aHostedEvent(
      slug: slug,
      dates: [saturday(dec26), saturday(jan9)],
    );
    final app = hostApp(event: event);
    await openHosted(tester, app, date: jan9);
    await press(tester, inBar('Edit'));
    expect(isPicked(tester, 'Only Sat, Jan 9, 2027'), isTrue);
    await press(tester, inSheet('All upcoming dates'));
    await press(tester, inSheet('Continue'));
    expect(find.byType(EventFormScreen), findsOneWidget);
    expect(app.at, editEventPath(slug));
    await type(tester, 'Venue', 'The new hall');
    await press(tester, find.text('Save changes'));
    expect(app.updates, [
      {'venue_name': 'The new hall'},
    ]);
    expect(find.byType(EventFormScreen), findsNothing);
    expect(app.at, eventPath(slug, date: jan9));
    expect(find.text('Your changes are saved.'), findsOneWidget);
    expect(_day(tester), 'Saturday, January 9, 2027');
  });

  testWidgets('a cancelled event is edited in its own words', (tester) async {
    await openHosted(tester, hostApp(event: market(isOff: true)));
    await press(tester, inBar('Edit'));
    expect(inSheet('A short note'), findsOneWidget);
    expect(inSheet('The whole event'), findsOneWidget);
    expect(inSheet('Its details and photo'), findsOneWidget);
    await press(tester, inSheet('Continue'));
    // Its times stay as they are while it is off.
    expect(find.byType(FormPick), findsNothing);
    expect(field('Note for this date'), findsOneWidget);
  });

  testWidgets('a date that is off is put back on from its page', (
    tester,
  ) async {
    final app = hostApp();
    await openHosted(tester, app, date: jan2);
    app.api.actionResult = market(on: {jan2});
    await press(tester, _inCard('Put it back on'));
    expect(inSheet('Anyone attending is told.'), findsOneWidget);
    expect(
      inSheet('Your note “Hall closed for New Year” stays on the page.'),
      findsOneWidget,
    );
    await press(tester, inSheet('Put it back on'));
    expect(argsOf(app, 'restoreDate'), [
      [slug, jan2],
    ]);
    expect(inBar('Sat, Jan 2, 2027 is back on.'), findsOneWidget);
    expect(_inCard('Will you be there?'), findsOneWidget);
    expect(_day(tester), 'Saturday, January 2, 2027');
  });

  testWidgets('cancel goes to the whole event when the date is off', (
    tester,
  ) async {
    await openHosted(tester, hostApp(), date: jan2);
    await press(tester, inBar('Cancel event'));
    expect(inSheet('Cancel Riverside Farmers Market?'), findsOneWidget);
  });

  testWidgets('what is said is in view, however far down it was asked', (
    tester,
  ) async {
    final app = hostApp();
    await openHosted(tester, app, height: 700);
    app.api.actionResult = market(on: {jan2});
    await press(tester, inDates('Put it back on'));
    await press(tester, inSheet('Put it back on'));
    final said = tester.getRect(inBar('Sat, Jan 2, 2027 is back on.'));
    expect(said.top, greaterThan(0));
    expect(said.bottom, lessThan(700));
  });

  testWidgets('a refusal that changed nothing stays in the sheet', (
    tester,
  ) async {
    final app = hostApp()..api.failures['cancel'] = busy('Too many requests.');
    await openHosted(tester, app);
    app.api.calls.clear();
    await _askWhole(tester);
    await press(tester, inSheet('Cancel event'));
    expect(inSheet('Too many requests.'), findsOneWidget);
    expect(app.api.callsTo('detail'), isEmpty);
    app.api
      ..failures.clear()
      ..actionResult = market(isOff: true);
    final held = app.api.hold('cancel');
    await tester.tap(inSheet('Cancel event'));
    await tester.pump();
    // The old message goes as soon as it is tried again.
    expect(inSheet('Too many requests.'), findsNothing);
    held.complete();
    await settle(tester);
    expect(inBar('Riverside Farmers Market is cancelled.'), findsOneWidget);
  });

  testWidgets('two quick presses send one request', (tester) async {
    final app = hostApp()..api.actionResult = market(isOff: true);
    await openHosted(tester, app);
    await _askWhole(tester);
    final held = app.api.hold('cancel');
    final button = tester.widget<FilledButton>(
      find.descendant(of: sheet, matching: find.byType(FilledButton)),
    );
    button.onPressed!();
    button.onPressed!();
    await tester.pump();
    expect(inSheet('Cancelling…'), findsOneWidget);
    held.complete();
    await settle(tester);
    expect(app.api.callsTo('cancel'), hasLength(1));
  });

  testWidgets('an answer after another member signs in is ignored', (
    tester,
  ) async {
    final app = hostApp()..api.actionResult = market(isOff: true);
    await openHosted(tester, app);
    final held = app.api.hold('cancel');
    await _askWhole(tester);
    await press(tester, inSheet('Cancel event'));
    app.api.detailResult = market(canEdit: false);
    app.signIn('ben');
    await settle(tester);
    expect(sheet, findsNothing);
    held.complete();
    await settle(tester);
    expect(find.textContaining('is cancelled'), findsNothing);
    expect(_inCard('Will you be there?'), findsOneWidget);
  });

  group('beside the photo', () {
    String? cover(WidgetTester tester) => tester
        .widget<EventCover>(find.byType(EventCover).hitTestable().first)
        .url;

    testWidgets('an answer does not hide a newer photo', (tester) async {
      final app = hostApp()
        ..api.actionResult = market(offToo: {dec26}, coverUrl: 'old');
      await openHosted(tester, app);
      final held = app.api.hold('cancelDate');
      await _askDate(tester);
      await tester.tap(inSheet('Cancel date'));
      await tester.pump();
      app.container
          .read(eventChangesProvider.notifier)
          .add(const PhotoSaved(slug: slug, url: 'new'));
      held.complete();
      await settle(tester);
      expect(inBar('Sat, Dec 26 is cancelled.'), findsOneWidget);
      expect(cover(tester), 'new');
    });

    testWidgets('only the newest news is told', (tester) async {
      final app = hostApp()..api.actionResult = market(offToo: {dec26});
      await openHosted(tester, app);
      final news = app.container.read(pendingHostNewsProvider.notifier);
      news.tell(slug, HostNews.saved);
      await settle(tester);
      expect(find.text('Your changes are saved.'), findsOneWidget);
      await _askDate(tester);
      await press(tester, inSheet('Cancel date'));
      expect(find.text('Your changes are saved.'), findsNothing);
      expect(find.text('Sat, Dec 26 is cancelled.'), findsOneWidget);
      news.tell(slug, HostNews.saved);
      await settle(tester);
      expect(find.text('Your changes are saved.'), findsOneWidget);
      expect(find.text('Sat, Dec 26 is cancelled.'), findsNothing);
    });

    testWidgets('a photo that failed can still be sent again', (tester) async {
      final app = hostApp()
        ..api.actionResult = market(offToo: {dec26})
        ..api.failures['removeCover'] = busy('No room.');
      await openHosted(tester, app);
      unawaited(
        app.container
            .read(eventPhotosProvider.notifier)
            .send(slug, const PhotoChange.remove()),
      );
      await settle(tester);
      expect(find.text('Try again'), findsOneWidget);
      await _askDate(tester);
      await press(tester, inSheet('Cancel date'));
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('Sat, Dec 26 is cancelled.'), findsOneWidget);
    });
  });

  testWidgets('another page of the event does not tell it too', (tester) async {
    final app = hostApp()..api.actionResult = market(offToo: {dec26});
    await openHosted(tester, app);
    tester.takeAnnouncements();
    await _askDate(tester);
    await press(tester, inSheet('Cancel date'));
    app.api.detailResult = market(offToo: {dec26});
    unawaited(app.router.push(eventPath(slug, date: dec26)));
    await settle(tester);
    expect(find.text('This date is cancelled').hitTestable(), findsOneWidget);
    const said = 'Sat, Dec 26 is cancelled.';
    expect(inBar(said).hitTestable(), findsNothing);
    app.api.actionResult = market(isOff: true);
    await press(tester, inBar('Cancel event').hitTestable());
    await press(tester, inSheet('Cancel event'));
    expect(tester.takeAnnouncements().map((a) => a.message), [
      said,
      'Riverside Farmers Market is cancelled.',
    ]);
  });

  testWidgets('asking anew takes the last news away', (tester) async {
    final app = hostApp()..api.actionResult = market(offToo: {dec26});
    await openHosted(tester, app);
    await _askDate(tester);
    await press(tester, inSheet('Cancel date'));
    expect(inBar('Sat, Dec 26 is cancelled.'), findsOneWidget);
    await press(tester, _inCard('Put it back on'));
    expect(inBar('Sat, Dec 26 is cancelled.'), findsNothing);
  });

  group('fits', () {
    final states = <String, (EventDetail, Future<void> Function(WidgetTester))>{
      'host': (market(), (_) async {}),
      'host-off': (market(isOff: true), (_) async {}),
      'host-edit': (market(), (tester) => press(tester, inBar('Edit'))),
      'host-cancel': (
        market(),
        (tester) => press(tester, inBar('Cancel event')),
      ),
      'host-confirm': (market(), _askWhole),
      'host-date': (
        market(),
        (tester) async {
          await press(tester, inBar('Edit'));
          await press(tester, inSheet('Continue'));
        },
      ),
      'host-back': (
        market(isOff: true),
        (tester) => press(tester, inBar('Put it back on')),
      ),
    };
    for (final phone in testPhones) {
      for (final MapEntry(key: name, value: (event, act)) in states.entries) {
        testWidgets('$name, ${phoneName(phone)}', (tester) async {
          final isPage = name == 'host' || name == 'host-off';
          await openHosted(
            tester,
            hostApp(event: event),
            phone: phone,
            height: isPage ? 5000 : 700,
          );
          await act(tester);
          await tester.pump(const Duration(seconds: 1));
          expect(tester.takeException(), isNull);
          await expectAccessible(tester);
        });
      }
    }
  });
}
