// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'my_plants_mirror.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// `users/{uid}/my_plants`, the read-only mirror the server rebuilds after
/// every change. Metadata changes are included so [MirrorSnapshot.isFromCache]
/// flips to false when the server answers, even with an unchanged list.

@ProviderFor(myPlantsMirror)
final myPlantsMirrorProvider = MyPlantsMirrorFamily._();

/// `users/{uid}/my_plants`, the read-only mirror the server rebuilds after
/// every change. Metadata changes are included so [MirrorSnapshot.isFromCache]
/// flips to false when the server answers, even with an unchanged list.

final class MyPlantsMirrorProvider
    extends
        $FunctionalProvider<
          AsyncValue<MirrorSnapshot>,
          MirrorSnapshot,
          Stream<MirrorSnapshot>
        >
    with $FutureModifier<MirrorSnapshot>, $StreamProvider<MirrorSnapshot> {
  /// `users/{uid}/my_plants`, the read-only mirror the server rebuilds after
  /// every change. Metadata changes are included so [MirrorSnapshot.isFromCache]
  /// flips to false when the server answers, even with an unchanged list.
  MyPlantsMirrorProvider._({
    required MyPlantsMirrorFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'myPlantsMirrorProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$myPlantsMirrorHash();

  @override
  String toString() {
    return r'myPlantsMirrorProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<MirrorSnapshot> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<MirrorSnapshot> create(Ref ref) {
    final argument = this.argument as String;
    return myPlantsMirror(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is MyPlantsMirrorProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$myPlantsMirrorHash() => r'd5ba996d4d235b712b7a6063ce6cc8321b238544';

/// `users/{uid}/my_plants`, the read-only mirror the server rebuilds after
/// every change. Metadata changes are included so [MirrorSnapshot.isFromCache]
/// flips to false when the server answers, even with an unchanged list.

final class MyPlantsMirrorFamily extends $Family
    with $FunctionalFamilyOverride<Stream<MirrorSnapshot>, String> {
  MyPlantsMirrorFamily._()
    : super(
        retry: null,
        name: r'myPlantsMirrorProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// `users/{uid}/my_plants`, the read-only mirror the server rebuilds after
  /// every change. Metadata changes are included so [MirrorSnapshot.isFromCache]
  /// flips to false when the server answers, even with an unchanged list.

  MyPlantsMirrorProvider call(String uid) =>
      MyPlantsMirrorProvider._(argument: uid, from: this);

  @override
  String toString() => r'myPlantsMirrorProvider';
}
