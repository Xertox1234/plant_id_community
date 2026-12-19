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

/// The newest blog post. Null when there is none or the feed failed: Home
/// then shows no post card and no error.

@ProviderFor(homeLatestPost)
final homeLatestPostProvider = HomeLatestPostProvider._();

/// The newest blog post. Null when there is none or the feed failed: Home
/// then shows no post card and no error.

final class HomeLatestPostProvider
    extends
        $FunctionalProvider<
          AsyncValue<BlogPostSummary?>,
          BlogPostSummary?,
          FutureOr<BlogPostSummary?>
        >
    with $FutureModifier<BlogPostSummary?>, $FutureProvider<BlogPostSummary?> {
  /// The newest blog post. Null when there is none or the feed failed: Home
  /// then shows no post card and no error.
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

String _$homeLatestPostHash() => r'aaf5150142a0a2b2433a3db9667f4cc5485895ae';

/// The most recent forum thread that is not pinned. Null when there is none
/// or the feed failed.

@ProviderFor(homeThread)
final homeThreadProvider = HomeThreadProvider._();

/// The most recent forum thread that is not pinned. Null when there is none
/// or the feed failed.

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
  /// or the feed failed.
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
