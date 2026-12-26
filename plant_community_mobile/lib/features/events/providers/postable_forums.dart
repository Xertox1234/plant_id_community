/// The forums an event's thread can be started in. Ported from
/// web/src/hooks/usePostableForums.ts.
library;

import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../forum/providers/forum_providers.dart';
import '../utils/load_failure.dart';

part 'postable_forums.g.dart';

/// [label] is what the forum is called among the others: two of one name have
/// their [category] beside it.
typedef PostableForum = ({
  String slug,
  String name,
  String category,
  String label,
});

/// Every forum [viewer] can post in now, in the forum's own order.
///
/// While someone else is signed in it is loading: what the server lets them do
/// says nothing of [viewer], whose form can be waiting for them.
///
/// Not `whenData`, as for [boards].
@riverpod
AsyncValue<List<PostableForum>> postableForums(Ref ref, String? viewer) {
  if (ref.watch(forumViewerProvider) != viewer) return const AsyncLoading();
  final feed = ref.watch(categoriesProvider(viewer));
  if (!feed.hasValue) {
    // Asked for again, it is loading, not failed still.
    return hasFailed(feed, asked: null)
        ? AsyncError(feed.error!, feed.stackTrace!)
        : const AsyncLoading();
  }
  final open = [
    for (final category in feed.requireValue)
      for (final forum in category.forums)
        if (forum.canPost && !forum.isClosed && !forum.isLocked)
          (slug: forum.slug, name: forum.title, category: category.title),
  ];
  final seen = <String>{};
  final shared = {
    for (final forum in open)
      if (!seen.add(forum.name)) forum.name,
  };
  return AsyncData([
    for (final (:slug, :name, :category) in open)
      (
        slug: slug,
        name: name,
        category: category,
        label: shared.contains(name) ? '$name ($category)' : name,
      ),
  ]);
}
