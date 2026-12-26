// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'postable_forums.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// Every forum [viewer] can post in now, in the forum's own order.
///
/// While someone else is signed in it is loading: what the server lets them do
/// says nothing of [viewer], whose form can be waiting for them.
///
/// Not `whenData`, as for [boards].

@ProviderFor(postableForums)
final postableForumsProvider = PostableForumsFamily._();

/// Every forum [viewer] can post in now, in the forum's own order.
///
/// While someone else is signed in it is loading: what the server lets them do
/// says nothing of [viewer], whose form can be waiting for them.
///
/// Not `whenData`, as for [boards].

final class PostableForumsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<PostableForum>>,
          AsyncValue<List<PostableForum>>,
          AsyncValue<List<PostableForum>>
        >
    with $Provider<AsyncValue<List<PostableForum>>> {
  /// Every forum [viewer] can post in now, in the forum's own order.
  ///
  /// While someone else is signed in it is loading: what the server lets them do
  /// says nothing of [viewer], whose form can be waiting for them.
  ///
  /// Not `whenData`, as for [boards].
  PostableForumsProvider._({
    required PostableForumsFamily super.from,
    required String? super.argument,
  }) : super(
         retry: null,
         name: r'postableForumsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$postableForumsHash();

  @override
  String toString() {
    return r'postableForumsProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $ProviderElement<AsyncValue<List<PostableForum>>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<List<PostableForum>> create(Ref ref) {
    final argument = this.argument as String?;
    return postableForums(ref, argument);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<List<PostableForum>> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<List<PostableForum>>>(
        value,
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PostableForumsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$postableForumsHash() => r'df7ba3c388eac1d86d928101b76f4e21c1756c64';

/// Every forum [viewer] can post in now, in the forum's own order.
///
/// While someone else is signed in it is loading: what the server lets them do
/// says nothing of [viewer], whose form can be waiting for them.
///
/// Not `whenData`, as for [boards].

final class PostableForumsFamily extends $Family
    with $FunctionalFamilyOverride<AsyncValue<List<PostableForum>>, String?> {
  PostableForumsFamily._()
    : super(
        retry: null,
        name: r'postableForumsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// Every forum [viewer] can post in now, in the forum's own order.
  ///
  /// While someone else is signed in it is loading: what the server lets them do
  /// says nothing of [viewer], whose form can be waiting for them.
  ///
  /// Not `whenData`, as for [boards].

  PostableForumsProvider call(String? viewer) =>
      PostableForumsProvider._(argument: viewer, from: this);

  @override
  String toString() => r'postableForumsProvider';
}
