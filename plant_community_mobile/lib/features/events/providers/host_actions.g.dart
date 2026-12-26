// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'host_actions.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// [viewer]'s actions on an event from one [page] of it and the sheets over
/// that. Its state is what the page has to say: another open page of the event
/// follows the change but does not tell it too.

@ProviderFor(HostActions)
final hostActionsProvider = HostActionsFamily._();

/// [viewer]'s actions on an event from one [page] of it and the sheets over
/// that. Its state is what the page has to say: another open page of the event
/// follows the change but does not tell it too.
final class HostActionsProvider
    extends $NotifierProvider<HostActions, HostSaid?> {
  /// [viewer]'s actions on an event from one [page] of it and the sheets over
  /// that. Its state is what the page has to say: another open page of the event
  /// follows the change but does not tell it too.
  HostActionsProvider._({
    required HostActionsFamily super.from,
    required (String, String?, Object) super.argument,
  }) : super(
         retry: null,
         name: r'hostActionsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$hostActionsHash();

  @override
  String toString() {
    return r'hostActionsProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  HostActions create() => HostActions();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(HostSaid? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<HostSaid?>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is HostActionsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$hostActionsHash() => r'e542b072cdfc96a1f73a0db9c9a5f3a978f2e800';

/// [viewer]'s actions on an event from one [page] of it and the sheets over
/// that. Its state is what the page has to say: another open page of the event
/// follows the change but does not tell it too.

final class HostActionsFamily extends $Family
    with
        $ClassFamilyOverride<
          HostActions,
          HostSaid?,
          HostSaid?,
          HostSaid?,
          (String, String?, Object)
        > {
  HostActionsFamily._()
    : super(
        retry: null,
        name: r'hostActionsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// [viewer]'s actions on an event from one [page] of it and the sheets over
  /// that. Its state is what the page has to say: another open page of the event
  /// follows the change but does not tell it too.

  HostActionsProvider call(String slug, String? viewer, Object page) =>
      HostActionsProvider._(argument: (slug, viewer, page), from: this);

  @override
  String toString() => r'hostActionsProvider';
}

/// [viewer]'s actions on an event from one [page] of it and the sheets over
/// that. Its state is what the page has to say: another open page of the event
/// follows the change but does not tell it too.

abstract class _$HostActions extends $Notifier<HostSaid?> {
  late final _$args = ref.$arg as (String, String?, Object);
  String get slug => _$args.$1;
  String? get viewer => _$args.$2;
  Object get page => _$args.$3;

  HostSaid? build(String slug, String? viewer, Object page);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<HostSaid?, HostSaid?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<HostSaid?, HostSaid?>,
              HostSaid?,
              Object?,
              Object?
            >;
    return element.handleCreate(
      ref,
      () => build(_$args.$1, _$args.$2, _$args.$3),
    );
  }
}
