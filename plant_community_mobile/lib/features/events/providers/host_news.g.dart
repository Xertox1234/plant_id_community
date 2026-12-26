// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'host_news.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The news not said yet, by the event's slug. The form tells it, and the
/// event's page takes it, whether it was open under the form or opens after it.

@ProviderFor(PendingHostNews)
final pendingHostNewsProvider = PendingHostNewsProvider._();

/// The news not said yet, by the event's slug. The form tells it, and the
/// event's page takes it, whether it was open under the form or opens after it.
final class PendingHostNewsProvider
    extends $NotifierProvider<PendingHostNews, Map<String, HostNews>> {
  /// The news not said yet, by the event's slug. The form tells it, and the
  /// event's page takes it, whether it was open under the form or opens after it.
  PendingHostNewsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'pendingHostNewsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$pendingHostNewsHash();

  @$internal
  @override
  PendingHostNews create() => PendingHostNews();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, HostNews> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Map<String, HostNews>>(value),
    );
  }
}

String _$pendingHostNewsHash() => r'd2fd78f2346e91d4ff53a6d5e162e07583484e44';

/// The news not said yet, by the event's slug. The form tells it, and the
/// event's page takes it, whether it was open under the form or opens after it.

abstract class _$PendingHostNews extends $Notifier<Map<String, HostNews>> {
  Map<String, HostNews> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<Map<String, HostNews>, Map<String, HostNews>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<Map<String, HostNews>, Map<String, HostNews>>,
              Map<String, HostNews>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// The threads that failed and are not told of yet, by the event's slug. Told
/// and taken like [PendingHostNews].

@ProviderFor(PendingThreadFailures)
final pendingThreadFailuresProvider = PendingThreadFailuresProvider._();

/// The threads that failed and are not told of yet, by the event's slug. Told
/// and taken like [PendingHostNews].
final class PendingThreadFailuresProvider
    extends
        $NotifierProvider<PendingThreadFailures, Map<String, ThreadFailure>> {
  /// The threads that failed and are not told of yet, by the event's slug. Told
  /// and taken like [PendingHostNews].
  PendingThreadFailuresProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'pendingThreadFailuresProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$pendingThreadFailuresHash();

  @$internal
  @override
  PendingThreadFailures create() => PendingThreadFailures();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, ThreadFailure> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Map<String, ThreadFailure>>(value),
    );
  }
}

String _$pendingThreadFailuresHash() =>
    r'631d83d1371e1ed7de419e49eee453750acd4b50';

/// The threads that failed and are not told of yet, by the event's slug. Told
/// and taken like [PendingHostNews].

abstract class _$PendingThreadFailures
    extends $Notifier<Map<String, ThreadFailure>> {
  Map<String, ThreadFailure> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<Map<String, ThreadFailure>, Map<String, ThreadFailure>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                Map<String, ThreadFailure>,
                Map<String, ThreadFailure>
              >,
              Map<String, ThreadFailure>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
