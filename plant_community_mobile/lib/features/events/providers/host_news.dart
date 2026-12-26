import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../forum/providers/forum_providers.dart' show forumViewerProvider;

part 'host_news.g.dart';

/// What the host has just done to an event, for its page to say.
enum HostNews {
  published,

  /// Published, but the thread asked for with it was not started.
  publishedWithoutThread,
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

/// Why a new event has no forum thread: the server's [code] for it, and the
/// slug of the [forum] it was asked for in.
typedef ThreadFailure = ({String code, String forum});

/// The threads that failed and are not told of yet, by the event's slug. Told
/// and taken like [PendingHostNews].
@Riverpod(keepAlive: true)
class PendingThreadFailures extends _$PendingThreadFailures {
  @override
  Map<String, ThreadFailure> build() {
    ref.watch(forumViewerProvider);
    return const {};
  }

  void tell(String slug, ThreadFailure failure) =>
      state = {...state, slug: failure};

  void take(String slug) => state = {...state}..remove(slug);
}
