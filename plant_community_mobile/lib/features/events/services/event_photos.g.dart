// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'event_photos.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The photos of the member's events, by slug, until they are saved and shown or
/// given up. Whoever signs out or in lets go of all of them.
///
/// It owns the file of every change it is given.

@ProviderFor(EventPhotos)
final eventPhotosProvider = EventPhotosProvider._();

/// The photos of the member's events, by slug, until they are saved and shown or
/// given up. Whoever signs out or in lets go of all of them.
///
/// It owns the file of every change it is given.
final class EventPhotosProvider
    extends $NotifierProvider<EventPhotos, Map<String, EventPhoto>> {
  /// The photos of the member's events, by slug, until they are saved and shown or
  /// given up. Whoever signs out or in lets go of all of them.
  ///
  /// It owns the file of every change it is given.
  EventPhotosProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'eventPhotosProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$eventPhotosHash();

  @$internal
  @override
  EventPhotos create() => EventPhotos();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, EventPhoto> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Map<String, EventPhoto>>(value),
    );
  }
}

String _$eventPhotosHash() => r'15b48455f26b7e484e4ea1951a28826ddfd698c5';

/// The photos of the member's events, by slug, until they are saved and shown or
/// given up. Whoever signs out or in lets go of all of them.
///
/// It owns the file of every change it is given.

abstract class _$EventPhotos extends $Notifier<Map<String, EventPhoto>> {
  Map<String, EventPhoto> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref as $Ref<Map<String, EventPhoto>, Map<String, EventPhoto>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<Map<String, EventPhoto>, Map<String, EventPhoto>>,
              Map<String, EventPhoto>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
