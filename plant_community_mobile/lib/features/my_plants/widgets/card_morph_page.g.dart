// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'card_morph_page.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The plant whose card is flying (or being dragged) between its tile and
/// the expanded page, or null. Its tile paints only its empty slot
/// meanwhile, so the plant never shows twice.

@ProviderFor(MorphInFlight)
final morphInFlightProvider = MorphInFlightProvider._();

/// The plant whose card is flying (or being dragged) between its tile and
/// the expanded page, or null. Its tile paints only its empty slot
/// meanwhile, so the plant never shows twice.
final class MorphInFlightProvider
    extends $NotifierProvider<MorphInFlight, String?> {
  /// The plant whose card is flying (or being dragged) between its tile and
  /// the expanded page, or null. Its tile paints only its empty slot
  /// meanwhile, so the plant never shows twice.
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
  Override overrideWithValue(String? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<String?>(value),
    );
  }
}

String _$morphInFlightHash() => r'4e755a8ace0c605ffebfbef1f8ceba33ee2ce6c4';

/// The plant whose card is flying (or being dragged) between its tile and
/// the expanded page, or null. Its tile paints only its empty slot
/// meanwhile, so the plant never shows twice.

abstract class _$MorphInFlight extends $Notifier<String?> {
  String? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<String?, String?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<String?, String?>,
              String?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
