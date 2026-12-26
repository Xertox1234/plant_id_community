import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/auth/login_screen.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/providers/events_providers.dart';
import 'package:plant_community_mobile/features/events/screens/event_form_screen.dart';
import 'package:plant_community_mobile/features/events/screens/event_screen.dart';
import 'package:plant_community_mobile/features/events/screens/events_screen.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/utils/event_form.dart';
import 'package:plant_community_mobile/features/events/widgets/event_cover.dart';
import 'package:plant_community_mobile/features/events/widgets/event_sheets.dart';
import 'package:plant_community_mobile/features/events/widgets/form_fields.dart';
import 'package:plant_community_mobile/services/auth_service.dart';

import '../forum/support/forum_test_support.dart';
import 'support/form_app.dart';
import 'support/phone_matrix.dart';

const _lost = EventFailure(
  FailureKind.offline,
  'Check your connection and try again.',
);
const _ended = EventFailure(FailureKind.refused, 'x', status: 401);

final _publish = find.text('Publish event');
final _save = find.text('Save changes');
final _leaveTitle = find.text('Leave without publishing?');
final _form = find.byType(EventFormScreen);
final _edit = editEventPath(formSlug);
final _page = eventPath(formSlug);

/// Long enough to have the whole form on screen.
const _tall = 2600.0;

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await settle(tester);
}

/// Picks a photo, which is really copied.
Future<void> _addPhoto(
  WidgetTester tester,
  FormApp app, {
  String button = 'Add a photo',
}) async {
  app.hasPhoto();
  await tester.ensureVisible(find.text(button));
  await tester.runAsync(() async {
    await tester.tap(find.text(button));
    for (var i = 0; i < 200 && find.byType(Image).evaluate().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await tester.pump();
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await settle(tester);
}

String _pathShown(WidgetTester tester) =>
    (tester.widget<Image>(find.byType(Image)).image as FileImage).file.path;

void main() {
  setUpAll(loadAppFonts);

  group('shots', () {
    testWidgets('create-new', (tester) async {
      await pumpForm(tester, FormApp(), height: _tall);
      expect(find.widgetWithText(AppBar, 'Create event'), findsOneWidget);
      expect(find.text('Add a photo'), findsOneWidget);
      // Tomorrow, by the clock of the phone's zone.
      expect(valueOf(tester, 'Starts'), 'Sat, Jan 9, 2027');
      expect(valueOf(tester, 'Ends'), 'Sat, Jan 9, 2027');
      expect(valueOf(tester, 'Start time'), '9:00 AM');
      expect(valueOf(tester, 'End time'), '3:00 PM');
      expect(valueOf(tester, 'Time zone'), 'Edmonton, Calgary (Mountain Time)');
      expect(valueOf(tester, 'Country'), 'Canada');
      expect(field('How often'), findsNothing);
      expect(field('Link to join'), findsNothing);
      expect(find.textContaining('forum'), findsNothing);
      expect(
        find.text('It goes live right away. You can edit or cancel it later.'),
        findsOneWidget,
      );
    });

    testWidgets('create', (tester) async {
      final app = FormApp();
      app.api.detailResult = aHostedEvent();
      await pumpForm(tester, app);
      await fillIn(tester);
      await type(tester, 'Street address', '305 Northside Drive');
      await type(tester, 'Description', 'Hot cider by the door.');
      await type(tester, 'Website or store page', 'northside.example');
      await press(tester, field('Repeats'));
      expect(field('First date'), findsOneWidget);
      await press(tester, field('Last date'));
      // A picked day stays that day, whatever zone the phone is in.
      await tester.tap(find.text('30'));
      await tester.tap(find.text('OK'));
      await settle(tester);
      expect(valueOf(tester, 'Last date'), 'Sat, Jan 30, 2027');
      expect(
        find.text(
          '4 Saturdays, from Jan 9 to Jan 30. People reply to each date '
          'separately.',
        ),
        findsOneWidget,
      );
      await press(tester, _publish);

      expect(app.bodies.single, {
        'title': 'Northside Winter Market',
        'description': 'Hot cider by the door.',
        'category': 'farmers-market',
        'venue_name': 'Northside Curling Club',
        'address': '305 Northside Drive',
        'city': 'Calgary',
        'region': 'AB',
        'country': 'CA',
        'online_url': '',
        'external_url': 'https://northside.example',
        'timezone': 'America/Edmonton',
        'all_day': false,
        'start_date': '2027-01-09',
        'start_time': '09:00',
        'end_date': '2027-01-09',
        'end_time': '15:00',
        'repeat': {
          'interval': 1,
          'weekdays': [5],
          'until': '2027-01-30',
        },
      });
      // Its page takes the form's place, and Back leads to the list.
      expect(_form, findsNothing);
      expect(app.router.state.uri.path, _page);
      expect(find.text('Your event is live.'), findsOneWidget);
      final lists = app.api.callsTo('list').length;
      await _back(tester);
      expect(find.byType(EventScreen), findsNothing);
      expect(find.byType(EventsScreen), findsOneWidget);
      expect(app.api.callsTo('list').length, greaterThanOrEqualTo(lists));
    });

    testWidgets('create-online', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await type(tester, 'Name', 'Winter light');
      await press(tester, find.text('Other'));
      await type(tester, 'Venue', 'Kept for later');
      await press(tester, find.text('Online'));
      expect(field('Venue'), findsNothing);
      expect(
        find.text('Anyone who opens the event can see this link.'),
        findsOneWidget,
      );
      await press(tester, _publish);
      expect(find.text('Add the link people join with.'), findsOneWidget);
      await type(tester, 'Link to join', 'meet.example/abc');
      await settle(tester);
      expect(find.text('Add the link people join with.'), findsNothing);

      // What was typed is still there, and not sent.
      await press(tester, find.text('In person'));
      expect(textOf(tester, 'Venue'), 'Kept for later');
      await press(tester, find.text('Online'));
      await press(tester, _publish);
      expect(app.bodies.single['online_url'], 'https://meet.example/abc');
      expect(app.bodies.single['venue_name'], '');
      expect(app.bodies.single['country'], '');
    });

    testWidgets('create-bad', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await type(tester, 'Venue', 'Hall');
      await type(tester, 'City', 'Calgary');
      await pick(tester, 'Province or state', 'Alberta');
      await press(tester, field('End time'));
      await tester.tap(find.byIcon(Icons.keyboard_outlined));
      await settle(tester);
      await tester.enterText(
        find
            .descendant(
              of: find.byType(TimePickerDialog),
              matching: find.byType(TextField),
            )
            .first,
        '8',
      );
      await tester.tap(find.text('AM'));
      await tester.tap(find.text('OK'));
      await settle(tester);
      expect(valueOf(tester, 'End time'), '8:00 AM');
      // Nothing is wrong until it is sent.
      expect(find.text('The end is before the start.'), findsNothing);
      await press(tester, _publish);

      expect(app.bodies, isEmpty);
      expect(
        find.text('Three things need fixing before this can go live.'),
        findsOneWidget,
      );
      expect(find.text('Give your event a name.'), findsOneWidget);
      expect(find.text('Pick a category.'), findsOneWidget);
      expect(find.text('The end is before the start.'), findsOneWidget);
      // The first of them, in view and focused.
      await settle(tester);
      final name = tester.widget<FormWords>(field('Name'));
      expect(name.focusNode.hasPrimaryFocus, isTrue);
      expect(tester.getRect(field('Name')).top, greaterThan(56));
      expect(tester.getRect(field('Name')).bottom, lessThan(700));

      await type(tester, 'Name', 'Swap');
      expect(
        find.text('Two things need fixing before this can go live.'),
        findsOneWidget,
      );
      await press(tester, _publish);
      await settle(tester);
      final category = tester.getRect(find.text('Pick a category.'));
      expect(category.top, greaterThan(56));
      expect(category.bottom, lessThan(760));
    });

    testWidgets('create-leave', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await type(tester, 'Name', 'Swap');
      await tester.tap(find.byIcon(LucideIcons.x));
      await settle(tester);
      expect(_leaveTitle, findsOneWidget);
      expect(find.text('What you’ve filled in will be lost.'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Leave')).dy,
        lessThan(tester.getTopLeft(find.text('Keep editing')).dy),
      );
      await press(tester, find.text('Keep editing'));
      expect(textOf(tester, 'Name'), 'Swap');

      await tester.tap(find.byIcon(LucideIcons.x));
      await settle(tester);
      await press(tester, find.text('Leave'));
      expect(_form, findsNothing);
      expect(app.at, AppRoutes.events);

      // It was left for good.
      unawaited(app.router.push(newEventPath));
      await settle(tester);
      expect(textOf(tester, 'Name'), '');
    });

    testWidgets('create-photo', (tester) async {
      final app = FormApp();
      app.api.coverResult = aHostedEvent(coverUrl: 'https://x.test/c.jpg');
      await pumpForm(tester, app);
      await _addPhoto(tester, app);
      expect(find.text('Change photo'), findsOneWidget);
      final first = _pathShown(tester);

      await press(tester, find.text('Remove'));
      expect(find.text('Add a photo'), findsOneWidget);
      expect(File(first).existsSync(), isFalse);

      await _addPhoto(tester, app);
      final second = _pathShown(tester);
      final create = app.api.hold('create');
      final cover = app.api.hold('setCover');
      await fillIn(tester);
      await press(tester, _publish);
      expect(app.api.callsTo('setCover'), isEmpty);
      create.complete();
      await settle(tester);
      // The page is there while the photo is still on its way.
      expect(app.router.state.uri.path, _page);
      expect(app.api.callsTo('setCover').single.args, [formSlug, second]);
      expect(File(second).existsSync(), isTrue);
      cover.complete();
      await settle(tester);
      expect(File(second).existsSync(), isFalse);
    });

    testWidgets('edit', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app, form: _edit, under: _page, height: _tall);
      expect(find.widgetWithText(AppBar, 'Edit event'), findsOneWidget);
      expect(
        find.text(
          'Changes apply to all upcoming dates. If the time or place changes, '
          'anyone attending is told.',
        ),
        findsOneWidget,
      );
      expect(textOf(tester, 'Name'), 'Riverside Farmers Market');
      expect(textOf(tester, 'Venue'), 'Riverside Community Hall');
      expect(valueOf(tester, 'First date'), 'Sat, Dec 26, 2026');
      expect(valueOf(tester, 'Last date'), 'Sat, Apr 24, 2027');
      expect(valueOf(tester, 'Province or state'), 'Alberta');
      expect(
        find.textContaining('18 Saturdays, from Dec 26, 2026'),
        findsOneWidget,
      );
      expect(_save, findsOneWidget);
      expect(find.textContaining('It goes live'), findsNothing);
      expect(find.textContaining('forum'), findsNothing);
    });
  });

  group('publishing', () {
    testWidgets('a_lost_answer_sends_the_same_key', (tester) async {
      final app = FormApp()..api.failures['create'] = _lost;
      await pumpForm(tester, app);
      await fillIn(tester);
      await press(tester, _publish);
      expect(
        find.text(
          'We couldn’t confirm that your event was published. It may already '
          'be live. Check your connection, then publish again before you '
          'change anything, and it won’t be listed twice.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('another tab'), findsNothing);

      app.api.failures.clear();
      await press(tester, _publish);
      expect(app.keys, hasLength(2));
      expect(app.keys.first, app.keys.last);
      expect(
        app.keys.first,
        matches(RegExp(r'^[\da-f]{8}(-[\da-f]{4}){3}-[\da-f]{12}$')),
      );
      expect(app.bodies.first, app.bodies.last);
      expect(app.router.state.uri.path, _page);
    });

    testWidgets('changed_content_gets_a_new_key', (tester) async {
      final app = FormApp()..api.failures['create'] = _lost;
      await pumpForm(tester, app);
      await fillIn(tester);
      await press(tester, _publish);
      await type(tester, 'Name', 'Another market');
      await press(tester, _publish);
      // Back as it was: the first one may be live.
      await type(tester, 'Name', 'Northside Winter Market');
      await press(tester, _publish);
      final [first, second, third] = app.keys;
      expect(second, isNot(first));
      expect(third, first);
    });

    testWidgets('two_quick_presses_publish_once', (tester) async {
      final app = FormApp();
      final create = app.api.hold('create');
      await pumpForm(tester, app);
      await fillIn(tester);
      // Both before the next frame, which closes the button.
      await tester.tap(_publish);
      await tester.tap(_publish);
      await settle(tester);
      expect(app.bodies, hasLength(1));
      expect(find.text('Publishing…'), findsOneWidget);
      create.complete();
      await settle(tester);
      expect(app.bodies, hasLength(1));
    });

    testWidgets('a server error shows under its input', (tester) async {
      final app = FormApp()
        ..api.failures['create'] = const EventFailure(
          FailureKind.refused,
          'x',
          status: 400,
          fields: {'start_date': 'Pick a later date.'},
        );
      await pumpForm(tester, app);
      await fillIn(tester);
      await press(tester, _publish);
      expect(find.text('Pick a later date.'), findsOneWidget);
      expect(
        find.text('One thing needs fixing before this can go live.'),
        findsOneWidget,
      );
      expect(
        tester.widget<FormPick>(field('Starts')).focusNode.hasPrimaryFocus,
        isTrue,
      );
      // Another date is another answer; another name is not.
      await type(tester, 'Name', 'Swap');
      expect(find.text('Pick a later date.'), findsOneWidget);
      await press(tester, field('All day'));
      expect(find.text('Pick a later date.'), findsNothing);
    });

    testWidgets('every input says what is wrong with it', (tester) async {
      final seen = <String>{};
      Future<void> check(
        String what,
        EventFormState form, [
        Future<void> Function()? change,
      ]) async {
        final names = shownFields(form);
        seen.addAll(names);
        final app = FormApp()
          ..api.failures['update'] = EventFailure(
            FailureKind.refused,
            'x',
            status: 400,
            fields: {for (final name in names) name: 'Wrong: $name'},
          );
        await pumpForm(tester, app, form: _edit, height: _tall);
        await type(tester, 'Name', 'Swap');
        await change?.call();
        await press(tester, _save);
        expect(app.updates, hasLength(1), reason: what);
        for (final name in names) {
          expect(find.text('Wrong: $name'), findsOneWidget, reason: what);
        }
        await tester.pumpWidget(const SizedBox());
      }

      final weekly = fromEvent(aHostedEvent());
      await check('weekly', weekly);
      await check(
        'all day',
        weekly.copyWith(allDay: true),
        () => press(tester, field('All day')),
      );
      await check(
        'online',
        weekly.copyWith(place: EventPlace.online),
        () async {
          await press(tester, find.text('Online'));
          await type(tester, 'Link to join', 'https://example.com/join');
        },
      );
      // All there are: with everything on.
      expect(seen, shownFields(weekly.copyWith(alsoOnline: true)).toSet());
    });

    testWidgets('a refused All day is explained under it', (tester) async {
      final handle = tester.ensureSemantics();
      final app = FormApp()
        ..api.detailResult = aHostedEvent(isRepeating: false)
        ..api.failures['update'] = const EventFailure(
          FailureKind.refused,
          'x',
          status: 400,
          fields: {'all_day': 'This has already started.'},
        );
      await pumpForm(tester, app, form: _edit, height: _tall);
      await press(tester, field('All day'));
      await press(tester, _save);
      final said = find.descendant(
        of: field('All day'),
        matching: find.text('This has already started.'),
      );
      expect(said, findsOneWidget);
      expect(
        find.semantics.byLabel(
          RegExp(r'^All day\n[^]*This has already started\.$'),
        ),
        isSemantics(hasToggledState: true, isToggled: true),
      );
      await press(tester, field('All day'));
      expect(said, findsNothing);
      handle.dispose();
    });

    testWidgets('an error on no input of the form is at its top', (
      tester,
    ) async {
      final app = FormApp()
        ..api.failures['create'] = const EventFailure(
          FailureKind.refused,
          'x',
          status: 400,
          fields: {'online_url': 'Check this value.'},
        );
      await pumpForm(tester, app);
      await fillIn(tester);
      await press(tester, _publish);
      final notice = find.text(
        'One thing needs fixing before this can go live.\n'
        'Online url: Check this value.',
      );
      expect(tester.getRect(notice).top, greaterThan(56));
      expect(tester.getRect(notice).bottom, lessThan(300));
    });

    testWidgets('a refusal says why, and stays unsaid once it is sent again', (
      tester,
    ) async {
      final app = FormApp()
        ..api.failures['create'] = const EventFailure(
          FailureKind.refused,
          'x',
          status: 429,
          code: 'daily_limit',
        );
      await pumpForm(tester, app);
      await fillIn(tester);
      await press(tester, _publish);
      final text = find.textContaining('as many events as you can in 24 hours');
      expect(text, findsOneWidget);
      app.api.hold('create');
      await press(tester, _publish);
      expect(text, findsNothing);
    });

    testWidgets('the length limits count as the server does', (tester) async {
      await pumpForm(tester, FormApp());
      // A flag is one character to a reader and two to the server.
      await type(tester, 'Name', '🇨🇦' * 70);
      expect(textOf(tester, 'Name'), '🇨🇦' * 60);
      await type(tester, 'City', 'x' * 90);
      expect(textOf(tester, 'City'), 'x' * 80);
    });
  });

  group('what goes with what', () {
    testWidgets('a repeat can be set to end up to a year ahead', (
      tester,
    ) async {
      await pumpForm(tester, FormApp());
      await press(tester, field('Repeats'));
      await press(tester, field('Last date'));
      final calendar = tester.widget<DatePickerDialog>(
        find.byType(DatePickerDialog),
      );
      // The day the form's own rule allows, from Jan 9, 2027.
      expect(calendar.lastDate, DateTime(2028, 1, 9));
    });

    testWidgets('another country clears the province', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await fillIn(tester);
      await pick(tester, 'Country', 'United States');
      expect(valueOf(tester, 'Province or state'), '');
      await press(tester, _publish);
      expect(find.text('Pick a province or state.'), findsOneWidget);
      await pick(tester, 'Province or state', 'Washington');
      await press(tester, _publish);
      expect(app.bodies.single['region'], 'WA');
      expect(app.bodies.single['country'], 'US');
    });

    testWidgets('a zone that is not listed is offered', (tester) async {
      final app = FormApp(zone: 'America/Detroit');
      await pumpForm(tester, app);
      expect(valueOf(tester, 'Time zone'), 'Detroit');
      await pick(tester, 'Time zone', 'Vancouver, Victoria (Pacific Time)');
      await pick(tester, 'Time zone', 'Detroit');
      await fillIn2(tester);
      await press(tester, _publish);
      expect(app.bodies.single['timezone'], 'America/Detroit');
    });

    testWidgets('a new first date takes the end with it', (tester) async {
      await pumpForm(tester, FormApp());
      await press(tester, field('Starts'));
      await tester.tap(find.text('15'));
      await tester.tap(find.text('OK'));
      await settle(tester);
      expect(valueOf(tester, 'Starts'), 'Fri, Jan 15, 2027');
      expect(valueOf(tester, 'Ends'), 'Fri, Jan 15, 2027');
    });

    testWidgets('an all-day event has no times', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await fillIn(tester);
      await press(tester, field('All day'));
      expect(field('Start time'), findsNothing);
      await press(tester, _publish);
      expect(app.bodies.single['all_day'], isTrue);
      expect(app.bodies.single['start_time'], isNull);
    });

    testWidgets('the days of a repeat', (tester) async {
      await pumpForm(tester, FormApp());
      await press(tester, field('Repeats'));
      final days = find.byType(FormDays);
      await press(tester, find.descendant(of: days, matching: find.text('W')));
      expect(tester.widget<FormDays>(days).days, [5, 2]);
      await pick(tester, 'How often', 'Every two weeks');
      expect(valueOf(tester, 'How often'), 'Every two weeks');
    });
  });

  group('who may', () {
    testWidgets('no_permission_shows_the_note', (tester) async {
      final app = FormApp(options: const EventOptions());
      await pumpForm(tester, app);
      expect(
        find.text('Hosting events comes with a premium account'),
        findsOneWidget,
      );
      expect(field('Name'), findsNothing);
      expect(_publish, findsNothing);
      await press(tester, find.text('See all events'));
      expect(app.at, AppRoutes.events);
      expect(_form, findsNothing);
    });

    testWidgets('a new event asks the server who may host, each time', (
      tester,
    ) async {
      final app = FormApp();
      await pumpForm(tester, app);
      expect(app.api.callsTo('options'), hasLength(2));
      app.router.pop();
      await settle(tester);
      // The list still has the last answer.
      app.api.optionsResult = const EventOptions();
      unawaited(app.router.push(newEventPath));
      await settle(tester);
      expect(field('Name'), findsNothing);
      expect(find.textContaining('premium'), findsOneWidget);
    });

    testWidgets('back on the list, what a new event asked is not asked again', (
      tester,
    ) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await fillIn(tester);
      final before = app.api.callsTo('options').length;
      final asked = app.api.hold('options');
      await press(tester, _publish);
      app.router.pop();
      await settle(tester);
      expect(app.at, AppRoutes.events);
      expect(app.api.callsTo('options'), hasLength(before + 1));
      asked.complete();
      await settle(tester);
      expect(app.api.callsTo('options'), hasLength(before + 1));
    });

    for (final isRefused in [true, false]) {
      testWidgets('${isRefused ? 'a refusal' : 'a new event'} has the list ask '
          'again who may host and where', (tester) async {
        final app = FormApp();
        // Whoever looks at it, also while the form is in front.
        app.container.listen(eventOptionsProvider('amy'), (_, _) {});
        await pumpForm(tester, app);
        await fillIn(tester);
        final asked = app.api.callsTo('options').length;
        if (isRefused) {
          app.api.failures['create'] = const EventFailure(
            FailureKind.refused,
            'No.',
            status: 403,
          );
        }
        app.api.optionsResult = const EventOptions(
          cities: [EventCity(key: 'banff', label: 'Banff, AB')],
        );
        await press(tester, _publish);
        expect(app.api.callsTo('options'), hasLength(asked + 1));
        final options = app.container.read(eventOptionsProvider('amy')).value;
        expect(options?.canCreate, isFalse);
        expect(options?.cities.single.label, 'Banff, AB');
        expect(_form, isRefused ? findsOneWidget : findsNothing);
      });
    }

    testWidgets('signed out shows the sign-in button', (tester) async {
      final app = FormApp(viewer: null);
      await pumpForm(tester, app);
      expect(find.text('Sign in to host events'), findsOneWidget);
      expect(find.textContaining('Log in'), findsNothing);
      app.signIn('amy');
      await settle(tester);
      expect(field('Name'), findsOneWidget);
    });

    testWidgets('the form can be loaded again', (tester) async {
      final app = FormApp()..api.failures['options'] = _lost;
      await pumpForm(tester, app);
      expect(find.text('The form didn’t load'), findsOneWidget);
      app.api.failures.clear();
      await press(tester, find.text('Try again'));
      expect(field('Name'), findsOneWidget);
      // The list's own retries.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));
    });

    testWidgets('an event that is gone', (tester) async {
      final app = FormApp();
      app.api.failures['detail'] = const EventFailure(FailureKind.gone, 'x');
      await pumpForm(tester, app, form: _edit);
      expect(find.text('This event isn’t available'), findsOneWidget);
      await press(tester, find.text('See all events'));
      expect(app.at, AppRoutes.events);
    });

    testWidgets('somebody else’s event opens its page', (tester) async {
      final app = FormApp();
      app.api.detailResult = aHostedEvent(canEdit: false);
      await pumpForm(tester, app, form: _edit);
      expect(_form, findsNothing);
      expect(app.router.state.uri.path, _page);
    });
  });

  group('leaving', () {
    testWidgets('the_back_gesture_asks_before_leaving', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await type(tester, 'Name', 'Swap');
      await _back(tester);
      expect(_leaveTitle, findsOneWidget);
      // Back once more closes the question, not the form.
      await _back(tester);
      expect(_leaveTitle, findsNothing);
      expect(textOf(tester, 'Name'), 'Swap');
      await _back(tester);
      await press(tester, find.text('Leave'));
      expect(app.at, AppRoutes.events);
      expect(_form, findsNothing);
    });

    testWidgets('an_unchanged_form_leaves_at_once', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await tester.tap(find.byIcon(LucideIcons.x));
      await settle(tester);
      expect(_form, findsNothing);

      // Put back as it was is unchanged too.
      unawaited(app.router.push(newEventPath));
      await settle(tester);
      await type(tester, 'Name', 'Swap');
      await type(tester, 'Name', '');
      await _back(tester);
      expect(_leaveTitle, findsNothing);
      expect(_form, findsNothing);
    });

    testWidgets('a photo alone is asked about, and let go of', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await _addPhoto(tester, app);
      final path = _pathShown(tester);
      await _back(tester);
      expect(_leaveTitle, findsOneWidget);
      expect(File(path).existsSync(), isTrue);
      await press(tester, find.text('Leave'));
      expect(File(path).existsSync(), isFalse);
    });

    testWidgets('while publishing it says what may happen', (tester) async {
      final app = FormApp();
      final create = app.api.hold('create');
      await pumpForm(tester, app);
      await fillIn(tester);
      await press(tester, _publish);
      await _back(tester);
      expect(
        find.text(
          'Your event is still being published, and it may go live after you '
          'leave.',
        ),
        findsOneWidget,
      );
      // Published while it asks: there is nothing left to ask.
      create.complete();
      await settle(tester);
      await settle(tester);
      expect(find.byType(EventSheet), findsNothing);
      expect(_form, findsNothing);
      expect(app.router.state.uri.path, _page);
    });

    testWidgets('left while publishing, nothing moves after', (tester) async {
      final app = FormApp();
      final create = app.api.hold('create');
      await pumpForm(tester, app);
      await _addPhoto(tester, app);
      final path = _pathShown(tester);
      await fillIn(tester);
      await press(tester, _publish);
      await _back(tester);
      await press(tester, find.text('Leave'));
      expect(app.at, AppRoutes.events);
      expect(File(path).existsSync(), isTrue);
      create.complete();
      await settle(tester);
      expect(app.at, AppRoutes.events);
      // The event is live, so its photo goes to it.
      expect(app.api.callsTo('setCover').single.args, [formSlug, path]);
    });

    testWidgets('after a lost answer it says it may be live', (tester) async {
      final app = FormApp()..api.failures['create'] = _lost;
      await pumpForm(tester, app);
      await fillIn(tester);
      await press(tester, _publish);
      await _back(tester);
      expect(
        find.textContaining('it may already be live. What you’ve filled in'),
        findsOneWidget,
      );
    });
  });

  group('a session that ends', () {
    testWidgets('a_session_ending_keeps_what_was_typed', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app);
      await fillIn(tester);
      app.signIn(null);
      await settle(tester);
      expect(
        find.text('Your session has ended. Sign in again.'),
        findsOneWidget,
      );
      expect(find.text('Sign in'), findsOneWidget);
      expect(_publish, findsNothing);
      expect(textOf(tester, 'Name'), 'Northside Winter Market');

      app.signIn('amy');
      await settle(tester);
      expect(textOf(tester, 'Name'), 'Northside Winter Market');
      await press(tester, _publish);
      expect(app.bodies.single['title'], 'Northside Winter Market');
    });

    testWidgets('another account gets a form of its own', (tester) async {
      final app = FormApp()..api.failures['create'] = _lost;
      await pumpForm(tester, app);
      await _addPhoto(tester, app);
      final path = _pathShown(tester);
      await fillIn(tester);
      await press(tester, _publish);
      app.signIn(null);
      await settle(tester);
      app.signIn('ben');
      await settle(tester);
      expect(File(path).existsSync(), isFalse);
      expect(textOf(tester, 'Name'), '');
      expect(textOf(tester, 'Venue'), '');
      expect(find.text('Add a photo'), findsOneWidget);

      app.api.failures.clear();
      await fillIn(tester);
      await press(tester, _publish);
      expect(app.bodies.first, app.bodies.last);
      expect(app.keys.first, isNot(app.keys.last));
    });

    /// In the app: the session ends as the form is sent, and Google signs the
    /// same account in again.
    Future<void> signInAgain(
      WidgetTester tester,
      FormApp app,
      FakeAuthService auth,
      Finder send,
      String method,
    ) async {
      app.api.failures[method] = _ended;
      await press(tester, send);
      auth.setAuth(const AuthState());
      await settle(tester);
      await press(tester, find.text('Sign in'));
      expect(find.byType(LoginScreen), findsOneWidget);
      await press(tester, find.text('Continue with Google'));
      await settle(tester);
      app.api.failures.clear();
      expect(find.byType(LoginScreen), findsNothing);
      expect(_form, findsOneWidget);
      expect(find.textContaining('session has ended'), findsNothing);
    }

    testWidgets('signing_in_again_from_the_form_keeps_what_was_typed', (
      tester,
    ) async {
      final auth = FakeAuthService(loggedIn: true);
      final app = FormApp(auth: auth);
      await pumpForm(tester, app);
      await _addPhoto(tester, app);
      final path = _pathShown(tester);
      await fillIn(tester);
      await signInAgain(tester, app, auth, _publish, 'create');
      expect(textOf(tester, 'Name'), 'Northside Winter Market');
      expect(valueOf(tester, 'Province or state'), 'Alberta');
      expect(_pathShown(tester), path);
      expect(File(path).existsSync(), isTrue);

      // Leaving is still asked about, and still leads to the list.
      await _back(tester);
      expect(_leaveTitle, findsOneWidget);
      await press(tester, find.text('Keep editing'));
      await press(tester, _publish);
      expect(app.bodies.last['title'], 'Northside Winter Market');
      expect(app.router.state.uri.path, _page);
      await _back(tester);
      expect(app.at, AppRoutes.events);
    });

    testWidgets(
      'signing_in_again_from_the_form_keeps_what_was_typed, editing',
      (tester) async {
        final auth = FakeAuthService(loggedIn: true);
        final app = FormApp(auth: auth);
        await pumpForm(tester, app, form: _edit, under: _page);
        await type(tester, 'Venue', 'The new hall');
        await signInAgain(tester, app, auth, _save, 'update');
        expect(textOf(tester, 'Venue'), 'The new hall');
        await press(tester, _save);
        expect(app.updates.last, {'venue_name': 'The new hall'});
        expect(_form, findsNothing);
        expect(app.router.state.uri.path, _page);
      },
    );

    testWidgets(
      'a form left from the sign-in screen goes at the next sign-in',
      (tester) async {
        final auth = FakeAuthService(loggedIn: true);
        final app = FormApp(auth: auth);
        await pumpForm(tester, app);
        await _addPhoto(tester, app);
        final path = _pathShown(tester);
        await fillIn(tester);
        auth.setAuth(const AuthState());
        await settle(tester);
        await press(tester, find.text('Sign in'));
        app.router.go(AppRoutes.events);
        await settle(tester);
        expect(_form, findsNothing);

        await auth.signInWithGoogle();
        await settle(tester);
        expect(File(path).existsSync(), isFalse);
        await press(tester, find.text('Create event'));
        expect(textOf(tester, 'Name'), '');
        expect(find.text('Add a photo'), findsOneWidget);
      },
    );

    testWidgets('coming back without signing in keeps it too', (tester) async {
      final auth = FakeAuthService(loggedIn: true);
      final app = FormApp(auth: auth);
      await pumpForm(tester, app);
      await fillIn(tester);
      auth.setAuth(const AuthState());
      await settle(tester);
      await press(tester, find.text('Sign in'));
      await _back(tester);
      expect(textOf(tester, 'Name'), 'Northside Winter Market');
    });
  });

  group('editing', () {
    testWidgets('edit_sends_only_what_changed', (tester) async {
      final app = FormApp();
      app.api.updateResult = aHostedEvent(title: 'Riverside Winter Market');
      await pumpForm(tester, app, form: _edit, under: _page);
      await type(tester, 'Name', 'Riverside Winter Market');
      await type(tester, 'City', 'Airdrie');
      await type(tester, 'City', 'Calgary');
      await press(tester, _save);
      expect(app.updates.single, {'title': 'Riverside Winter Market'});
      // Back on the page it was opened from, which has the new name.
      expect(_form, findsNothing);
      expect(app.router.state.uri.path, _page);
      expect(find.text('Riverside Winter Market'), findsWidgets);
      expect(find.text('Your changes are saved.'), findsOneWidget);
      await _back(tester);
      expect(app.at, AppRoutes.events);
    });

    testWidgets('it starts from the event as it is now', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app, form: _page);
      app.api.detailResult = aHostedEvent(title: 'Renamed elsewhere');
      unawaited(app.router.push(_edit));
      await settle(tester);
      expect(textOf(tester, 'Name'), 'Renamed elsewhere');
    });

    testWidgets('unchanged asks the server for nothing', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app, form: _edit, under: _page);
      await press(tester, _save);
      expect(app.updates, isEmpty);
      expect(app.router.state.uri.path, _page);
    });

    testWidgets('the page is at its top after an edit', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app, form: _page, height: 480);
      final scroll = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(EventScreen),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      scroll.jumpTo(300);
      unawaited(app.router.push(_edit));
      await settle(tester);
      await type(tester, 'Name', 'New');
      await press(tester, _save);
      expect(scroll.pixels, 0);
      expect(find.text('Your changes are saved.'), findsOneWidget);
    });

    testWidgets('a lost answer goes again with what it had', (tester) async {
      final app = FormApp()..api.failures['update'] = _lost;
      await pumpForm(tester, app, form: _edit, under: _page);
      await type(tester, 'Name', 'New');
      await press(tester, _save);
      expect(
        find.text(
          'We couldn’t confirm that your changes were saved. Check your '
          'connection, then save again.',
        ),
        findsOneWidget,
      );
      // It may be called that by now, so the old name has to be sent.
      await type(tester, 'Name', 'Riverside Farmers Market');
      await _back(tester);
      expect(find.text('Leave this page?'), findsOneWidget);
      await press(tester, find.text('Keep editing'));
      app.api.failures.clear();
      await press(tester, _save);
      expect(app.updates.last, {'title': 'Riverside Farmers Market'});
    });

    testWidgets('leaving asks in its own words', (tester) async {
      await pumpForm(tester, FormApp(), form: _edit, under: _page);
      await type(tester, 'Name', 'New');
      await _back(tester);
      expect(find.text('Leave without saving?'), findsOneWidget);
      expect(find.text('What you’ve changed won’t be saved.'), findsOneWidget);
      await press(tester, find.text('Leave'));
      expect(find.byType(EventScreen), findsOneWidget);
    });

    for (final (name, event, text) in [
      (
        'cancelled',
        aHostedEvent(status: EventStatus.cancelled),
        'Put the event back on to change its dates.',
      ),
      (
        'finished',
        // One day moved off the repeat's: nothing the host could mend now.
        aHostedEvent(dates: const [], weekdays: const [0]),
        'This event is over, so its dates can’t change.',
      ),
    ]) {
      testWidgets('the dates of a $name event are closed', (tester) async {
        final app = FormApp()..api.detailResult = event;
        await pumpForm(tester, app, form: _edit);
        expect(find.text(text), findsOneWidget);
        for (final label in ['First date', 'Start time', 'Time zone']) {
          expect(tester.widget<FormPick>(field(label)).onTap, isNull);
        }
        expect(tester.widget<FormSwitch>(field('Repeats')).onChanged, isNull);
        await type(tester, 'Name', 'New');
        await press(tester, _save);
        expect(app.updates.single, {'title': 'New'});
      });
    }

    testWidgets('cancelled under the form, it keeps the rest', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app, form: _edit, under: _page);
      await type(tester, 'Name', 'New');
      await press(tester, field('All day'));
      app.api.failures['update'] = const EventFailure(
        FailureKind.refused,
        'x',
        status: 409,
        code: 'event_cancelled',
      );
      await press(tester, _save);
      expect(
        find.text(
          'This event was cancelled while you were editing, so its dates can’t '
          'change. Your other changes are still here: save again to keep them.',
        ),
        findsOneWidget,
      );
      expect(valueOf(tester, 'Start time'), '9:00 AM');
      app.api.failures.clear();
      await press(tester, _save);
      expect(app.updates.last, {'title': 'New'});
    });

    testWidgets('turning the repeat off asks first', (tester) async {
      final app = FormApp();
      await pumpForm(tester, app, form: _edit, under: _page);
      await press(tester, field('Repeats'));
      expect(find.textContaining('Only Sat, Jan 2 stays on.'), findsOneWidget);
      await press(tester, find.text('Keep repeating'));
      expect(field('How often'), findsOneWidget);
      await press(tester, field('Repeats'));
      await press(tester, find.text('Turn off'));
      expect(valueOf(tester, 'Starts'), 'Sat, Jan 2, 2027');
      // On again, it is what it was.
      await press(tester, field('Repeats'));
      expect(valueOf(tester, 'First date'), 'Sat, Dec 26, 2026');
      await press(tester, field('Repeats'));
      await press(tester, find.text('Turn off'));
      await press(tester, _save);
      expect(app.updates.single, {
        'start_date': '2027-01-02',
        'end_date': '2027-01-02',
        'repeat': null,
      });
    });

    testWidgets('a photo alone is sent alone', (tester) async {
      final app = FormApp()
        ..api.detailResult = aHostedEvent(coverUrl: 'https://x.test/c.jpg')
        ..api.coverResult = aHostedEvent();
      await pumpForm(tester, app, form: _edit, under: _page);
      expect(
        find.descendant(of: _form, matching: find.byType(EventCover)),
        findsOneWidget,
      );
      await press(tester, find.text('Remove'));
      expect(find.text('Add a photo'), findsOneWidget);
      await press(tester, find.text('Keep the old photo'));
      expect(find.text('Add a photo'), findsNothing);
      await press(tester, find.text('Remove'));
      await press(tester, _save);
      expect(app.updates, isEmpty);
      expect(app.api.callsTo('removeCover').single.args, [formSlug]);
      expect(find.text('Your photo is removed.'), findsOneWidget);
    });
  });

  testWidgets('the_keyboard_never_hides_the_focused_field', (tester) async {
    for (final phone in [usualPhone, smallLargeText]) {
      final app = FormApp();
      await pumpForm(tester, app, phone: phone, height: 640);
      for (final label in [
        'Name',
        'City',
        'Description',
        'Website or store page',
      ]) {
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pump();
        // Low on the screen, where the keyboard comes up.
        await Scrollable.ensureVisible(
          tester.element(field(label)),
          alignment: 1,
        );
        await tester.pump();
        await tester.tap(
          find.descendant(of: field(label), matching: find.byType(TextField)),
        );
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await settle(tester);
        final cursor = tester
            .state<EditableTextState>(
              find.descendant(
                of: field(label),
                matching: find.byType(EditableText),
              ),
            )
            .renderEditable;
        final box = cursor.localToGlobal(Offset.zero) & cursor.size;
        final line = box.top + cursor.preferredLineHeight;
        expect(box.top, greaterThan(56), reason: label);
        expect(line, lessThanOrEqualTo(340), reason: label);
      }
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('fits_at_320_and_200_percent', (tester) async {
    final app = FormApp()..api.failures['create'] = _lost;
    await pumpForm(tester, app, phone: smallLargeText, height: 568);
    await press(tester, field('Repeats'));
    await press(tester, _publish);
    expect(tester.takeException(), isNull);
    await fillIn(tester);
    await press(tester, field('Repeats'));
    await press(tester, _publish);
    // Room is left for the form under a long failure.
    expect(tester.getSize(find.byType(Scrollable).first).height, isPositive);
    final button = tester.getRect(_publish);
    expect(button.bottom, lessThanOrEqualTo(568));
    await _back(tester);
    expect(find.text('Leave this page?'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a time can be picked on a narrow phone', (tester) async {
    for (final scale in [1.0, 2.0]) {
      final phone = (width: 320.0, scale: scale, brightness: Brightness.light);
      await pumpForm(tester, FormApp(), phone: phone, height: 568);
      await press(tester, field('End time'));
      // Typed, Flutter's picker cuts off its own OK here.
      expect(find.byIcon(Icons.keyboard_outlined), findsNothing);
      await tester.tap(find.text('AM'));
      await tester.tap(find.text('OK'));
      await settle(tester);
      expect(valueOf(tester, 'End time'), '3:00 AM');
      await press(tester, field('Starts'));
      await tester.tap(find.text('16'));
      await tester.tap(find.text('OK'));
      await settle(tester);
      expect(valueOf(tester, 'Starts'), 'Sat, Jan 16, 2027');
      await tester.pumpWidget(const SizedBox());
    }
  });

  group('every phone', () {
    for (final phone in testPhones) {
      testWidgets('filled in and wrong, ${phoneName(phone)}', (tester) async {
        await pumpForm(tester, FormApp(), phone: phone, height: 5200);
        await press(tester, field('Repeats'));
        await press(tester, _publish);
        expect(find.text('Pick the last date.'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectAccessible(tester);
      });

      testWidgets('editing, ${phoneName(phone)}', (tester) async {
        final app = FormApp()
          ..api.detailResult = aHostedEvent(status: EventStatus.cancelled);
        await pumpForm(tester, app, form: _edit, phone: phone, height: 5200);
        expect(tester.takeException(), isNull);
        await expectAccessible(tester);
      });
    }
  });

  testWidgets('a screen reader hears what each input is', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpForm(tester, FormApp(), height: _tall);
    await press(tester, field('Repeats'));
    await press(tester, _publish);
    expect(
      find.semantics.byLabel('Start time'),
      isSemantics(value: '9:00 AM', isButton: true),
    );
    expect(
      find.semantics.byLabel('Last date'),
      isSemantics(hint: 'Pick the last date.'),
    );
    expect(find.semantics.byLabel('Saturday'), isSemantics(isSelected: true));
    expect(
      find.semantics.byLabel('Category'),
      isSemantics(hint: 'Pick a category.'),
    );
    handle.dispose();
  });
}

/// [fillIn] where the zone gives no country.
Future<void> fillIn2(WidgetTester tester) async {
  await type(tester, 'Name', 'Swap');
  await press(tester, find.text('Market'));
  await type(tester, 'Venue', 'Hall');
  await type(tester, 'City', 'Detroit');
  await pick(tester, 'Country', 'United States');
  await pick(tester, 'Province or state', 'Washington');
}
