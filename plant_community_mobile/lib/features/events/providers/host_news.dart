import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../forum/providers/forum_providers.dart' show forumViewerProvider;

part 'host_news.g.dart';

/// What the host has just done to an event, for its page to say.
enum HostNews {
  published,
  saved,

  /// Only the photo is new or taken off: how that goes is all there is to say.
  photo,

  /// The form was saved as it was.
  unchanged,
}

/// The news not said yet, by the event's slug. The form tells it, and the
/// event's page takes it, whether it was open under the form or opens after it.
@Riverpod(keepAlive: true)
class PendingHostNews extends _$PendingHostNews {
  @override
  Map<String, HostNews> build() {
    ref.watch(forumViewerProvider);
    return const {};
  }

  void tell(String slug, HostNews news) => state = {...state, slug: news};

  void take(String slug) => state = {...state}..remove(slug);
}
