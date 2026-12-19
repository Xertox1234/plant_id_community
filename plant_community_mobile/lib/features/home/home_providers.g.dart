// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'home_providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The signed-in user's Firebase display name; null when there is none.

@ProviderFor(homeDisplayName)
final homeDisplayNameProvider = HomeDisplayNameProvider._();

/// The signed-in user's Firebase display name; null when there is none.

final class HomeDisplayNameProvider
    extends $FunctionalProvider<String?, String?, String?>
    with $Provider<String?> {
  /// The signed-in user's Firebase display name; null when there is none.
  HomeDisplayNameProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'homeDisplayNameProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$homeDisplayNameHash();

  @$internal
  @override
  $ProviderElement<String?> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  String? create(Ref ref) {
    return homeDisplayName(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(String? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<String?>(value),
    );
  }
}

String _$homeDisplayNameHash() => r'1cae73306d62a01624b44d52b55f4ba064e2609a';

/// The newest blog post. Null when there is none or the request failed:
/// Home then shows no post card and no error.
///
/// It asks the API itself and does not read `blogPostsProvider`: Home
/// refetches on pull-to-refresh and on resume, and doing that through the
/// blog list's provider would throw away the pages a reader has loaded there.

@ProviderFor(homeLatestPost)
final homeLatestPostProvider = HomeLatestPostProvider._();

/// The newest blog post. Null when there is none or the request failed:
/// Home then shows no post card and no error.
///
/// It asks the API itself and does not read `blogPostsProvider`: Home
/// refetches on pull-to-refresh and on resume, and doing that through the
/// blog list's provider would throw away the pages a reader has loaded there.

final class HomeLatestPostProvider
    extends
        $FunctionalProvider<
          AsyncValue<BlogPostSummary?>,
          BlogPostSummary?,
          FutureOr<BlogPostSummary?>
        >
    with $FutureModifier<BlogPostSummary?>, $FutureProvider<BlogPostSummary?> {
  /// The newest blog post. Null when there is none or the request failed:
  /// Home then shows no post card and no error.
  ///
  /// It asks the API itself and does not read `blogPostsProvider`: Home
  /// refetches on pull-to-refresh and on resume, and doing that through the
  /// blog list's provider would throw away the pages a reader has loaded there.
  HomeLatestPostProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'homeLatestPostProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$homeLatestPostHash();

  @$internal
  @override
  $FutureProviderElement<BlogPostSummary?> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<BlogPostSummary?> create(Ref ref) {
    return homeLatestPost(ref);
  }
}

String _$homeLatestPostHash() => r'4c31b57e2af2f171d2701dd92ddcf4b5bf02d5d6';

/// The most recent forum thread that is not pinned. Null when there is none
/// or the feed failed. It reads the forum home's own feed; invalidate
/// `homeRecentTopicsProvider` to fetch it again.

@ProviderFor(homeThread)
final homeThreadProvider = HomeThreadProvider._();

/// The most recent forum thread that is not pinned. Null when there is none
/// or the feed failed. It reads the forum home's own feed; invalidate
/// `homeRecentTopicsProvider` to fetch it again.

final class HomeThreadProvider
    extends
        $FunctionalProvider<
          AsyncValue<ForumRecentTopic?>,
          ForumRecentTopic?,
          FutureOr<ForumRecentTopic?>
        >
    with
        $FutureModifier<ForumRecentTopic?>,
        $FutureProvider<ForumRecentTopic?> {
  /// The most recent forum thread that is not pinned. Null when there is none
  /// or the feed failed. It reads the forum home's own feed; invalidate
  /// `homeRecentTopicsProvider` to fetch it again.
  HomeThreadProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'homeThreadProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$homeThreadHash();

  @$internal
  @override
  $FutureProviderElement<ForumRecentTopic?> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<ForumRecentTopic?> create(Ref ref) {
    return homeThread(ref);
  }
}

String _$homeThreadHash() => r'65edac561be3f6f38d44d4fe5701c74a3c2d91ee';
