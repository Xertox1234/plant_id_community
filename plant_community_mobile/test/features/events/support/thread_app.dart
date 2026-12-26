// The market's forum thread, in the app's own router.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/models/event.dart';
import 'package:plant_community_mobile/features/events/models/thread_event.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_buttons.dart';
import 'package:plant_community_mobile/features/events/widgets/thread_event_card.dart';
import 'package:plant_community_mobile/features/forum/models/models.dart';

import '../../forum/support/forum_test_support.dart';
import 'form_app.dart';
import 'phone_matrix.dart';

const threadPath = '/forum/topics/10';
const threadTitle = 'Riverside Farmers Market';

/// Friday, December 25, noon in Alberta.
FormApp threadApp(
  ThreadEvent? event, {
  String? viewer = 'amy',
  String title = threadTitle,
  List<ForumPost>? posts,
}) {
  FlutterSecureStorage.setMockInitialValues({});
  final app = FormApp(viewer: viewer, now: DateTime.utc(2026, 12, 25, 18));
  app.forum
    ..topicDetail = topicDetail(title: title, event: event)
    ..posts = CursorPage(items: posts ?? [post(id: 1), post(id: 2)]);
  return app;
}

/// A test that opens the thread, and closes it: the live connection has timers
/// that must end with it.
void testThread(String name, Future<void> Function(WidgetTester tester) body) =>
    testWidgets(name, (tester) async {
      await body(tester);
      final app = ProviderScope.containerOf(
        tester.element(find.byType(Navigator).first),
      );
      await tester.pumpWidget(const SizedBox());
      app.dispose();
    });

Future<void> openThread(
  WidgetTester tester,
  FormApp app, {
  TestPhone phone = usualPhone,
  double height = 1400,
}) async {
  await pumpForm(tester, app, form: threadPath, phone: phone, height: height);
}

final card = find.byType(ThreadEventCard);

Finder inCard(String text) =>
    find.descendant(of: card, matching: find.text(text));

Reply? replyShown(WidgetTester tester) =>
    tester.widget<ReplyButtons>(find.byType(ReplyButtons)).reply;

/// What is read out while [act] runs.
Future<List<String>> spokenDuring(
  WidgetTester tester,
  Future<void> Function() act,
) async {
  tester.takeAnnouncements();
  await act();
  return [for (final said in tester.takeAnnouncements()) said.message];
}
