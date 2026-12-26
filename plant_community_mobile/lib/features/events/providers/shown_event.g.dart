// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'shown_event.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The event and the date on screen, or null. Set by an event's page while it is
/// the one in view, so not while another page or another tab covers it.

@ProviderFor(ShownEvent)
final shownEventProvider = ShownEventProvider._();

/// The event and the date on screen, or null. Set by an event's page while it is
/// the one in view, so not while another page or another tab covers it.
final class ShownEventProvider
    extends $NotifierProvider<ShownEvent, EventOnScreen?> {
  /// The event and the date on screen, or null. Set by an event's page while it is
  /// the one in view, so not while another page or another tab covers it.
  ShownEventProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'shownEventProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$shownEventHash();

  @$internal
  @override
  ShownEvent create() => ShownEvent();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(EventOnScreen? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<EventOnScreen?>(value),
    );
  }
}

String _$shownEventHash() => r'18b0250b48c97570b9e20f64cd6329f018b7e4f9';

/// The event and the date on screen, or null. Set by an event's page while it is
/// the one in view, so not while another page or another tab covers it.

abstract class _$ShownEvent extends $Notifier<EventOnScreen?> {
  EventOnScreen? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<EventOnScreen?, EventOnScreen?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<EventOnScreen?, EventOnScreen?>,
              EventOnScreen?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
