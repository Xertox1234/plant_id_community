// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'my_plants_outbox.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The signed-in user's outbox. Commits held actions when the app goes to
/// the background, flushes when it comes back and when the mirror changes
/// from cached to live (the phone is back online).

@ProviderFor(myPlantsOutbox)
final myPlantsOutboxProvider = MyPlantsOutboxProvider._();

/// The signed-in user's outbox. Commits held actions when the app goes to
/// the background, flushes when it comes back and when the mirror changes
/// from cached to live (the phone is back online).

final class MyPlantsOutboxProvider
    extends $FunctionalProvider<MyPlantsOutbox, MyPlantsOutbox, MyPlantsOutbox>
    with $Provider<MyPlantsOutbox> {
  /// The signed-in user's outbox. Commits held actions when the app goes to
  /// the background, flushes when it comes back and when the mirror changes
  /// from cached to live (the phone is back online).
  MyPlantsOutboxProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'myPlantsOutboxProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$myPlantsOutboxHash();

  @$internal
  @override
  $ProviderElement<MyPlantsOutbox> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  MyPlantsOutbox create(Ref ref) {
    return myPlantsOutbox(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(MyPlantsOutbox value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<MyPlantsOutbox>(value),
    );
  }
}

String _$myPlantsOutboxHash() => r'5110f001827a9f5496fd34dfb110bc0e5a8d667e';
