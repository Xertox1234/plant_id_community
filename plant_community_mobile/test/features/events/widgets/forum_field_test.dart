// The Forum part of a new event's form.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/events/services/events_api.dart';
import 'package:plant_community_mobile/features/events/widgets/event_sheets.dart';
import 'package:plant_community_mobile/features/events/widgets/form_fields.dart';
import 'package:plant_community_mobile/services/api_service.dart';

import '../support/event_builders.dart';
import '../support/form_app.dart';
import '../support/phone_matrix.dart';

const _tall = 2600.0;
const _lost = EventFailure(
  FailureKind.offline,
  'Check your connection and try again.',
);
const _wrongForum = EventFailure(
  FailureKind.refused,
  'x',
  status: 400,
  fields: {'forum': 'You can’t post in that forum. Pick another.'},
);

final _publish = find.text('Publish event');
final _switch = field('Create forum thread');
const _none = 'There’s no forum you can post in.';
const _notLoaded = 'The forums didn’t load.';

FormApp _app() => FormApp()..forum.categories = someForums;

List<String> _choices(WidgetTester tester) => [
  for (final row in tester.widgetList<PickRow>(find.byType(PickRow))) row.title,
];

String? _error(WidgetTester tester) =>
    tester.widget<FormPick>(field('Forum')).error;

void main() {
  setUpAll(loadAppFonts);

  testWidgets('create: the Forum part', (tester) async {
    await pumpForm(tester, _app(), height: _tall);
    expect(find.text('Create forum thread'), findsOneWidget);
    expect(
      find.text(
        'A place to talk about the event. It shows the event with its reply '
        'buttons.',
      ),
      findsOneWidget,
    );
    expect(tester.widget<FormSwitch>(_switch).value, isFalse);
    expect(field('Forum'), findsNothing);

    await press(tester, _switch);
    expect(valueOf(tester, 'Forum'), '');
    expect(find.text('Pick a forum'), findsOneWidget);
    expect(
      find.text('The thread opens with your event’s name and description.'),
      findsOneWidget,
    );
    await pick(tester, 'Forum', 'Local meetups');
    expect(valueOf(tester, 'Forum'), 'Local meetups');
    expect(
      tester.getTopLeft(field('Website or store page')).dy,
      lessThan(tester.getTopLeft(_switch).dy),
    );
  });

  testWidgets('publish_with_a_thread_sends_the_forum', (tester) async {
    final app = _app();
    await pumpForm(tester, app, height: _tall);
    await fillIn(tester);
    await press(tester, _switch);
    await press(tester, _publish);
    expect(app.bodies, isEmpty);
    expect(_error(tester), 'Pick a forum for the thread.');

    await pick(tester, 'Forum', 'Local meetups');
    expect(_error(tester), isNull);
    await press(tester, _publish);
    expect(app.bodies.single['forum'], 'local-meetups');
    // A blank one is the server's to fill.
    expect(app.bodies.single['description'], '');
    expect(app.at, startsWith(eventPath(formSlug)));
  });

  testWidgets('without a thread no forum is sent', (tester) async {
    final app = _app();
    await pumpForm(tester, app, height: _tall);
    await fillIn(tester);
    await press(tester, _switch);
    await pick(tester, 'Forum', 'Local meetups');
    await press(tester, _switch);
    await press(tester, _publish);
    expect(app.bodies.single.keys, isNot(contains('forum')));
  });

  testWidgets('turned on again, it asks anew', (tester) async {
    await pumpForm(tester, _app(), height: _tall);
    await fillIn(tester);
    await press(tester, _switch);
    await press(tester, _publish);
    await press(tester, _switch);
    await press(tester, _switch);
    expect(_error(tester), isNull);
  });

  testWidgets('another forum keeps the key of an event that may be live', (
    tester,
  ) async {
    final app = _app()..api.failures['create'] = _lost;
    await pumpForm(tester, app, height: _tall);
    await fillIn(tester);
    await press(tester, _switch);
    await pick(tester, 'Forum', 'Local meetups');
    await press(tester, _publish);

    // Refused before the server looks for the first one: that may still be live.
    app.api.failures['create'] = _wrongForum;
    await press(tester, _publish);
    expect(_error(tester), 'You can’t post in that forum. Pick another.');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.textContaining('may already be live'), findsOneWidget);
    await press(tester, find.text('Keep editing'));

    app.api.failures.clear();
    await pick(tester, 'Forum', 'Introductions');
    expect(_error(tester), isNull);
    await press(tester, _publish);
    expect(
      [for (final body in app.bodies) body['forum']],
      ['local-meetups', 'local-meetups', 'introductions'],
    );
    expect(app.keys.toSet(), hasLength(1));
  });

  testWidgets('a forum refused as closed is not offered again', (tester) async {
    final app = _app()..api.failures['create'] = _wrongForum;
    await pumpForm(tester, app, height: _tall);
    await fillIn(tester);
    await press(tester, _switch);
    await pick(tester, 'Forum', 'Local meetups');
    app.forum.categories = [
      aForumCategory('Community', const [('introductions', 'Introductions')]),
    ];
    await press(tester, _publish);
    expect(_error(tester), 'You can’t post in that forum. Pick another.');
    expect(valueOf(tester, 'Forum'), 'Local meetups');
    await press(tester, field('Forum'));
    expect(_choices(tester), ['Introductions']);
    await press(tester, find.text('Introductions'));
    expect(_error(tester), isNull);
  });

  testWidgets('a_closed_forum_is_not_offered', (tester) async {
    final app = FormApp()
      ..forum.categories = [
        ...someForums,
        aForumCategory('A', const [('a', 'Closed')], isClosed: true),
        aForumCategory('B', const [('b', 'Locked')], isLocked: true),
        aForumCategory('C', const [('c', 'Read only')], canPost: false),
      ];
    await pumpForm(tester, app, height: _tall);
    await press(tester, _switch);
    await press(tester, field('Forum'));
    expect(_choices(tester), ['Local meetups', 'Introductions']);
  });

  testWidgets('two_forums_with_one_name_show_their_category', (tester) async {
    final app = FormApp()
      ..forum.categories = [
        aForumCategory('Calgary', const [('c-swap', 'Swaps'), ('c', 'Shops')]),
        aForumCategory('Toronto', const [('t-swap', 'Swaps')]),
      ];
    await pumpForm(tester, app, height: _tall);
    await press(tester, _switch);
    await press(tester, field('Forum'));
    expect(_choices(tester), ['Swaps (Calgary)', 'Shops', 'Swaps (Toronto)']);
    await press(tester, find.text('Swaps (Toronto)'));
    expect(valueOf(tester, 'Forum'), 'Swaps (Toronto)');
  });

  testWidgets('with no forum to post in, no thread is offered', (tester) async {
    await pumpForm(tester, FormApp(), height: _tall);
    expect(_switch, findsNothing);
    expect(find.text('Forum'), findsNothing);
  });

  testWidgets('an edit offers no thread', (tester) async {
    await pumpForm(
      tester,
      _app(),
      form: editEventPath(formSlug),
      height: _tall,
    );
    expect(field('Name'), findsOneWidget);
    expect(_switch, findsNothing);
  });

  // A 503 is retried by itself meanwhile, a 403 is not.
  for (final status in [403, 503]) {
    testWidgets('forums_that_did_not_load_can_be_asked_for_again, $status', (
      tester,
    ) async {
      final app = _app()
        ..forum.categoriesError = ApiException('no', statusCode: status);
      await pumpForm(tester, app, height: _tall);
      await press(tester, _switch);
      expect(find.text(_notLoaded), findsOneWidget);

      final gate = app.forum.fetchCategoriesGate = Completer<void>();
      app.forum.categoriesError = null;
      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(find.text(_notLoaded), findsNothing);
      expect(find.text('Loading…'), findsOneWidget);
      expect(tester.widget<FormPick>(field('Forum')).onTap, isNull);

      gate.complete();
      await settle(tester);
      await pick(tester, 'Forum', 'Local meetups');
      expect(valueOf(tester, 'Forum'), 'Local meetups');
      // The last of the retries.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });
  }

  testWidgets('forums that turn out to be none are not hidden once it is on', (
    tester,
  ) async {
    final app = FormApp();
    final gate = app.forum.fetchCategoriesGate = Completer<void>();
    await pumpForm(tester, app, height: _tall);
    await press(tester, _switch);
    gate.complete();
    await settle(tester);
    expect(find.text(_none), findsOneWidget);
    // The way out of it.
    await press(tester, _switch);
    expect(_switch, findsNothing);
  });

  testWidgets('a session ending keeps the forum picked', (tester) async {
    final app = _app();
    await pumpForm(tester, app, height: _tall);
    await fillIn(tester);
    await press(tester, _switch);
    await pick(tester, 'Forum', 'Local meetups');
    // As a guest is told.
    app.forum.categories = [
      aForumCategory('Community', const [
        ('local-meetups', 'Local meetups'),
      ], canPost: false),
    ];
    app.signIn(null);
    await settle(tester);
    app.forum.categories = someForums;
    app.signIn('amy');
    await settle(tester);
    expect(valueOf(tester, 'Forum'), 'Local meetups');
    await press(tester, _publish);
    expect(app.bodies.single['forum'], 'local-meetups');
  });

  testWidgets('a forum closed since is picked anew', (tester) async {
    final app = _app();
    await pumpForm(tester, app, height: _tall);
    await press(tester, _switch);
    await pick(tester, 'Forum', 'Local meetups');
    app.forum.categories = [
      aForumCategory('Community', const [('introductions', 'Introductions')]),
    ];
    app.signIn(null);
    await settle(tester);
    app.signIn('amy');
    await settle(tester);
    expect(valueOf(tester, 'Forum'), '');
    expect(find.text('Pick a forum'), findsOneWidget);
  });

  group('every phone', () {
    for (final phone in testPhones) {
      testWidgets(phoneName(phone), (tester) async {
        await pumpForm(tester, _app(), phone: phone, height: 5200);
        await press(tester, _switch);
        await press(tester, _publish);
        expect(tester.takeException(), isNull);
        await expectAccessible(tester);
        await tester.pumpWidget(const SizedBox());

        final app = FormApp()
          ..forum.categoriesError = ApiException('no', statusCode: 403);
        await pumpForm(tester, app, phone: phone, height: 5200);
        await press(tester, _switch);
        expect(tester.takeException(), isNull);
        await expectAccessible(tester);
      });
    }
  });
}
