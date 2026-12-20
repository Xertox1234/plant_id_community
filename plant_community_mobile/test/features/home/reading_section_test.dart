import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/blog/models/blog_post.dart';
import 'package:plant_community_mobile/features/forum/models/forum_home.dart';
import 'package:plant_community_mobile/features/forum/models/forum_topic.dart';
import 'package:plant_community_mobile/features/home/widgets/reading_section.dart';

import 'support/home_test_support.dart';

const _post = BlogPostSummary(
  id: 7,
  slug: 'winter-watering',
  title: 'Watering in winter',
  readingTime: 4,
);

ForumRecentTopic _thread({int replies = 12, bool solved = false}) =>
    ForumRecentTopic(
      id: 31,
      slug: 'yellow-leaves',
      title: 'Why are my pothos leaves yellow?',
      board: const ForumTopicBoardRef(id: 2, slug: 'help', title: 'Plant help'),
      replyCount: replies,
      isSolved: solved,
    );

Widget _section({
  BlogPostSummary? post,
  ForumRecentTopic? thread,
  HomeNav? nav,
  double textScale = 1,
}) => wrapHome(
  const SingleChildScrollView(
    padding: EdgeInsets.all(20),
    child: ReadingSection(),
  ),
  post: post,
  thread: thread,
  nav: nav,
  textScale: textScale,
);

void main() {
  testWidgets('heading, and All posts opens the blog', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_section(post: _post, nav: nav));
    await tester.pump();
    expect(find.text('Worth reading'), findsOneWidget);
    await tester.tap(find.text('All posts'));
    await tester.pumpAndSettle();
    expect(nav.location, '/blog');
  });

  testWidgets('post card shows title and reading time, and opens the post', (
    tester,
  ) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_section(post: _post, nav: nav));
    await tester.pump();
    expect(find.text('4 min read'), findsOneWidget);
    await tester.tap(find.text('Watering in winter'));
    await tester.pumpAndSettle();
    expect(nav.location, '/blog/winter-watering');
    expect(nav.extra, 'Watering in winter');
  });

  testWidgets('a post with no cover image has no empty cover box', (
    tester,
  ) async {
    setPhone(tester);
    await tester.pumpWidget(
      _section(
        post: const BlogPostSummary(id: 1, slug: 's', title: 'A post'),
      ),
    );
    await tester.pump();
    // Title and padding only: a 16:10 box at this width is 215 on its own.
    expect(
      tester.getSize(find.byKey(ReadingSection.postKey)).height,
      lessThan(120),
    );
  });

  testWidgets('no reading time, no reading-time line', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(
      _section(
        post: const BlogPostSummary(id: 1, slug: 's', title: 'A post'),
      ),
    );
    await tester.pump();
    expect(find.text('A post'), findsOneWidget);
    expect(find.textContaining('min read'), findsNothing);
  });

  testWidgets('thread card shows board and replies, and opens the thread', (
    tester,
  ) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_section(thread: _thread(), nav: nav));
    await tester.pump();
    expect(find.text('Plant help'), findsOneWidget);
    expect(find.text('12 replies'), findsOneWidget);
    expect(find.text('Solved'), findsNothing);
    await tester.tap(find.text('Why are my pothos leaves yellow?'));
    await tester.pumpAndSettle();
    expect(nav.location, '/forum/topics/31');
    expect(nav.extra, 'Why are my pothos leaves yellow?');
  });

  testWidgets('one reply is singular; solved shows a chip', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(
      _section(thread: _thread(replies: 1, solved: true)),
    );
    await tester.pump();
    expect(find.text('1 reply'), findsOneWidget);
    expect(find.text('Solved'), findsOneWidget);
  });

  testWidgets('nothing loaded: no cards, no error text, links still show', (
    tester,
  ) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_section(nav: nav));
    await tester.pump();
    expect(find.text('Worth reading'), findsOneWidget);
    expect(find.text('All posts'), findsOneWidget);
    expect(find.byKey(ReadingSection.postKey), findsNothing);
    expect(find.byKey(ReadingSection.threadKey), findsNothing);
    expect(find.textContaining(RegExp('error|Couldn|Could not')), findsNothing);
    await tester.tap(find.text('Care list'));
    await tester.pumpAndSettle();
    expect(nav.location, '/my-plants/care');
  });

  testWidgets('Look up care for any plant opens care', (tester) async {
    setPhone(tester);
    final nav = HomeNav();
    await tester.pumpWidget(_section(nav: nav));
    await tester.pump();
    await tester.tap(find.text('Look up care for any plant'));
    await tester.pumpAndSettle();
    expect(nav.location, '/care');
  });

  testWidgets('link rows are at least 44 high', (tester) async {
    setPhone(tester);
    await tester.pumpWidget(_section());
    await tester.pump();
    for (final key in [ReadingSection.careListKey, ReadingSection.careKey]) {
      expect(tester.getSize(find.byKey(key)).height, greaterThanOrEqualTo(44));
    }
  });

  testWidgets('holds at 375 wide and text scale 1.5', (tester) async {
    setPhone(tester, width: 375, height: 812);
    await tester.pumpWidget(
      _section(
        post: const BlogPostSummary(
          id: 1,
          slug: 's',
          title:
              'How to repot a root-bound monstera without losing a single '
              'leaf this winter',
          readingTime: 12,
        ),
        thread: _thread(replies: 1204, solved: true),
        textScale: 1.5,
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
