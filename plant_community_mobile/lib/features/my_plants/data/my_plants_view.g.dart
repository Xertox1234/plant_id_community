// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'my_plants_view.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(myPlantsView)
final myPlantsViewProvider = MyPlantsViewProvider._();

final class MyPlantsViewProvider
    extends $FunctionalProvider<MyPlantsView, MyPlantsView, MyPlantsView>
    with $Provider<MyPlantsView> {
  MyPlantsViewProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'myPlantsViewProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$myPlantsViewHash();

  @$internal
  @override
  $ProviderElement<MyPlantsView> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  MyPlantsView create(Ref ref) {
    return myPlantsView(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(MyPlantsView value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<MyPlantsView>(value),
    );
  }
}

String _$myPlantsViewHash() => r'54c8f71db8aa1e2fc53688f6dd4882e6d33348da';
