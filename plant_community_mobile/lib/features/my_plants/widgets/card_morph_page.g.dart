// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'card_morph_page.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The card flying (or being dragged) between its tile and the expanded
/// page, or null. Its tile paints only its empty slot meanwhile, so the
/// plant never shows twice.

@ProviderFor(MorphInFlight)
final morphInFlightProvider = MorphInFlightProvider._();

/// The card flying (or being dragged) between its tile and the expanded
/// page, or null. Its tile paints only its empty slot meanwhile, so the
/// plant never shows twice.
final class MorphInFlightProvider
    extends $NotifierProvider<MorphInFlight, MorphFlight?> {
  /// The card flying (or being dragged) between its tile and the expanded
  /// page, or null. Its tile paints only its empty slot meanwhile, so the
  /// plant never shows twice.
  MorphInFlightProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'morphInFlightProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$morphInFlightHash();

  @$internal
  @override
  MorphInFlight create() => MorphInFlight();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(MorphFlight? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<MorphFlight?>(value),
    );
  }
}

String _$morphInFlightHash() => r'408988f3efe7e285e55b3e3776099d67866b0d2e';

/// The card flying (or being dragged) between its tile and the expanded
/// page, or null. Its tile paints only its empty slot meanwhile, so the
/// plant never shows twice.

abstract class _$MorphInFlight extends $Notifier<MorphFlight?> {
  MorphFlight? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<MorphFlight?, MorphFlight?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<MorphFlight?, MorphFlight?>,
              MorphFlight?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
