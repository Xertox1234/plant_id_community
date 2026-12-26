// Where the event stands in the forum thread that was started for it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/events/widgets/reply_buttons.dart';
import 'package:plant_community_mobile/features/forum/widgets/post_card.dart';

import '../../events/support/event_builders.dart';
import '../../events/support/phone_matrix.dart';
import '../../events/support/thread_app.dart';
import '../support/forum_test_support.dart';

final _event = aThreadEvent(next: aMarketDay('2026-12-26'));
final _heading = find.byKey(const ValueKey('thread-title'));

void main() {
  setUpAll(loadAppFonts);

  testThread('the_title_is_not_repeated', (tester) async {
    await openThread(tester, threadApp(_event));
    expect(_heading, findsNothing);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text(threadTitle),
      ),
      findsOneWidget,
    );
    expect(inCard(threadTitle), findsOneWidget);
    expect(find.text(threadTitle), findsNWidgets(2));
  });

  testThread('it leads the page over the opening post', (tester) async {
    await openThread(tester, threadApp(_event));
    expect(
      tester.getBottomLeft(card).dy,
      lessThan(tester.getTopLeft(find.byType(PostCard).first).dy),
    );
  });

  testThread('it leads the page while the opening post waits', (tester) async {
    await openThread(tester, threadApp(_event, posts: [post(id: 2)]));
    expect(
      tester.getBottomLeft(card).dy,
      lessThan(tester.getTopLeft(find.byType(PostCard)).dy),
    );
  });

  testThread('the_card_shows_without_posts', (tester) async {
    await openThread(tester, threadApp(_event, posts: const []));
    expect(card, findsOneWidget);
    expect(find.byType(ReplyButtons), findsOneWidget);
    expect(find.text('No posts yet.'), findsOneWidget);
    expect(_heading, findsNothing);
  });

  testThread('a_thread_without_an_event_is_unchanged', (tester) async {
    await openThread(tester, threadApp(null, title: 'Plain talk'));
    expect(card, findsNothing);
    expect(tester.widget<Text>(_heading).data, 'Plain talk');
    expect(
      tester.getBottomLeft(_heading).dy,
      lessThan(tester.getTopLeft(find.byType(PostCard).first).dy),
    );
  });
}
