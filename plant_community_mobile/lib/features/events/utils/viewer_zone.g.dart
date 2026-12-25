// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'viewer_zone.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// An IANA zone name, or null when the phone cannot say.

@ProviderFor(viewerZone)
final viewerZoneProvider = ViewerZoneProvider._();

/// An IANA zone name, or null when the phone cannot say.

final class ViewerZoneProvider
    extends $FunctionalProvider<AsyncValue<String?>, String?, FutureOr<String?>>
    with $FutureModifier<String?>, $FutureProvider<String?> {
  /// An IANA zone name, or null when the phone cannot say.
  ViewerZoneProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'viewerZoneProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$viewerZoneHash();

  @$internal
  @override
  $FutureProviderElement<String?> $createElement($ProviderPointer pointer) =>
      $FutureProviderElement(pointer);

  @override
  FutureOr<String?> create(Ref ref) {
    return viewerZone(ref);
  }
}

String _$viewerZoneHash() => r'4a5387c4c31e7778c64dcca875e526eb7b53dd18';
