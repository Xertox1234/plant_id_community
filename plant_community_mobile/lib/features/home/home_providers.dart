import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../services/auth_service.dart';
import '../blog/models/blog_post.dart';
import '../blog/providers/blog_providers.dart';
import '../forum/models/forum_home.dart';
import '../forum/providers/forum_providers.dart';

part 'home_providers.g.dart';

/// The signed-in user's Firebase display name; null when there is none.
@riverpod
String? homeDisplayName(Ref ref) {
  final name = ref
      .watch(authServiceProvider.select((s) => s.firebaseUser?.displayName))
      ?.trim();
  return name == null || name.isEmpty ? null : name;
}

/// The newest blog post. Null when there is none or the feed failed: Home
/// then shows no post card and no error.
@riverpod
Future<BlogPostSummary?> homeLatestPost(Ref ref) async {
  try {
    final feed = await ref.watch(blogPostsProvider(null).future);
    return feed.items.isEmpty ? null : feed.items.first;
  } catch (_) {
    return null;
  }
}

/// The most recent forum thread that is not pinned. Null when there is none
/// or the feed failed.
@riverpod
Future<ForumRecentTopic?> homeThread(Ref ref) async {
  try {
    final topics = await ref.watch(
      homeRecentTopicsProvider(ref.watch(forumViewerProvider)).future,
    );
    for (final t in topics) {
      if (!t.isPinned) return t;
    }
    return null;
  } catch (_) {
    return null;
  }
}
