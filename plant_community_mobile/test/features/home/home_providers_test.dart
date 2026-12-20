import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/features/blog/models/blog_post.dart';
import 'package:plant_community_mobile/features/blog/services/blog_api.dart';
import 'package:plant_community_mobile/features/forum/models/forum_home.dart';
import 'package:plant_community_mobile/features/forum/models/forum_topic.dart';
import 'package:plant_community_mobile/features/forum/providers/forum_providers.dart';
import 'package:plant_community_mobile/features/home/home_providers.dart';

class _Api implements BlogApi {
  _Api(this.items);
  final List<BlogPostSummary>? items;

  @override
  Future<BlogPostPage> fetchPosts({String? tag, int offset = 0}) async {
    final items = this.items;
    if (items == null) throw Exception('offline');
    return BlogPostPage(items: items, totalCount: items.length);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ForumRecentTopic _topic(int id, {bool pinned = false}) => ForumRecentTopic(
  id: id,
  slug: 't$id',
  title: 'Topic $id',
  board: const ForumTopicBoardRef(id: 1, slug: 'b', title: 'Board'),
  replyCount: 0,
  isPinned: pinned,
);

ProviderContainer _container({
  List<BlogPostSummary>? posts,
  Future<List<ForumRecentTopic>> Function()? topics,
}) {
  final c = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      forumViewerProvider.overrideWithValue(null),
      blogApiProvider.overrideWithValue(_Api(posts)),
      if (topics != null)
        homeRecentTopicsProvider(null).overrideWith((ref) => topics()),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  test('latest post is the first of the feed', () async {
    final c = _container(
      posts: const [
        BlogPostSummary(id: 2, slug: 'b', title: 'Newest'),
        BlogPostSummary(id: 1, slug: 'a', title: 'Older'),
      ],
    );
    expect((await c.read(homeLatestPostProvider.future))?.title, 'Newest');
  });

  test('latest post is null for an empty feed', () async {
    final c = _container(posts: const []);
    expect(await c.read(homeLatestPostProvider.future), isNull);
  });

  test('latest post is null when the feed fails', () async {
    final c = _container();
    expect(await c.read(homeLatestPostProvider.future), isNull);
  });

  test('thread skips pinned topics', () async {
    final c = _container(
      topics: () async => [_topic(1, pinned: true), _topic(2), _topic(3)],
    );
    expect((await c.read(homeThreadProvider.future))?.id, 2);
  });

  test('thread is null when every topic is pinned', () async {
    final c = _container(topics: () async => [_topic(1, pinned: true)]);
    expect(await c.read(homeThreadProvider.future), isNull);
  });

  test('thread is null when the feed fails', () async {
    final c = _container(topics: () async => throw Exception('offline'));
    expect(await c.read(homeThreadProvider.future), isNull);
  });
}
