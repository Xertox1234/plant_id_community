// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'pending_actions.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The signed-in user's own outbox docs, metadata changes included so a
/// local write shows at once.

@ProviderFor(myPlantsActions)
final myPlantsActionsProvider = MyPlantsActionsFamily._();

/// The signed-in user's own outbox docs, metadata changes included so a
/// local write shows at once.

final class MyPlantsActionsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<ActionDoc>>,
          List<ActionDoc>,
          Stream<List<ActionDoc>>
        >
    with $FutureModifier<List<ActionDoc>>, $StreamProvider<List<ActionDoc>> {
  /// The signed-in user's own outbox docs, metadata changes included so a
  /// local write shows at once.
  MyPlantsActionsProvider._({
    required MyPlantsActionsFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'myPlantsActionsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$myPlantsActionsHash();

  @override
  String toString() {
    return r'myPlantsActionsProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<List<ActionDoc>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<ActionDoc>> create(Ref ref) {
    final argument = this.argument as String;
    return myPlantsActions(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is MyPlantsActionsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$myPlantsActionsHash() => r'6518670d9264a8286307bafe9325cfa166d9f1c4';

/// The signed-in user's own outbox docs, metadata changes included so a
/// local write shows at once.

final class MyPlantsActionsFamily extends $Family
    with $FunctionalFamilyOverride<Stream<List<ActionDoc>>, String> {
  MyPlantsActionsFamily._()
    : super(
        retry: null,
        name: r'myPlantsActionsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The signed-in user's own outbox docs, metadata changes included so a
  /// local write shows at once.

  MyPlantsActionsProvider call(String uid) =>
      MyPlantsActionsProvider._(argument: uid, from: this);

  @override
  String toString() => r'myPlantsActionsProvider';
}

/// Tracks every action of the signed-in user from the tap until the mirror
/// shows it, so the change never flickers back:
///
/// 1. held in the undo window ([hold]);
/// 2. written but not yet in the outbox stream ([writing]);
/// 3. in the outbox stream with no status;
/// 4. then one of: gone from the stream (applied; kept until its plant's
///    mirror lists its id in `applied_actions`, see
///    [PendingOverlay.settled]), present
///    with a status (rejected: no overlay, one notice), or its `set()`
///    failed ([failed]: no overlay, one notice). A failure retracts an
///    applied record, whichever arrives first.
///
/// Rejected ids the owner dismissed are remembered in [seenRejectionsKey], so
/// a notice is shown until dismissed and never again after, across restarts.

@ProviderFor(MyPlantsPending)
final myPlantsPendingProvider = MyPlantsPendingProvider._();

/// Tracks every action of the signed-in user from the tap until the mirror
/// shows it, so the change never flickers back:
///
/// 1. held in the undo window ([hold]);
/// 2. written but not yet in the outbox stream ([writing]);
/// 3. in the outbox stream with no status;
/// 4. then one of: gone from the stream (applied; kept until its plant's
///    mirror lists its id in `applied_actions`, see
///    [PendingOverlay.settled]), present
///    with a status (rejected: no overlay, one notice), or its `set()`
///    failed ([failed]: no overlay, one notice). A failure retracts an
///    applied record, whichever arrives first.
///
/// Rejected ids the owner dismissed are remembered in [seenRejectionsKey], so
/// a notice is shown until dismissed and never again after, across restarts.
final class MyPlantsPendingProvider
    extends $NotifierProvider<MyPlantsPending, PendingState> {
  /// Tracks every action of the signed-in user from the tap until the mirror
  /// shows it, so the change never flickers back:
  ///
  /// 1. held in the undo window ([hold]);
  /// 2. written but not yet in the outbox stream ([writing]);
  /// 3. in the outbox stream with no status;
  /// 4. then one of: gone from the stream (applied; kept until its plant's
  ///    mirror lists its id in `applied_actions`, see
  ///    [PendingOverlay.settled]), present
  ///    with a status (rejected: no overlay, one notice), or its `set()`
  ///    failed ([failed]: no overlay, one notice). A failure retracts an
  ///    applied record, whichever arrives first.
  ///
  /// Rejected ids the owner dismissed are remembered in [seenRejectionsKey], so
  /// a notice is shown until dismissed and never again after, across restarts.
  MyPlantsPendingProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'myPlantsPendingProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$myPlantsPendingHash();

  @$internal
  @override
  MyPlantsPending create() => MyPlantsPending();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(PendingState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<PendingState>(value),
    );
  }
}

String _$myPlantsPendingHash() => r'99aef19739b591499ebc8581b0d04b287aa8906d';

/// Tracks every action of the signed-in user from the tap until the mirror
/// shows it, so the change never flickers back:
///
/// 1. held in the undo window ([hold]);
/// 2. written but not yet in the outbox stream ([writing]);
/// 3. in the outbox stream with no status;
/// 4. then one of: gone from the stream (applied; kept until its plant's
///    mirror lists its id in `applied_actions`, see
///    [PendingOverlay.settled]), present
///    with a status (rejected: no overlay, one notice), or its `set()`
///    failed ([failed]: no overlay, one notice). A failure retracts an
///    applied record, whichever arrives first.
///
/// Rejected ids the owner dismissed are remembered in [seenRejectionsKey], so
/// a notice is shown until dismissed and never again after, across restarts.

abstract class _$MyPlantsPending extends $Notifier<PendingState> {
  PendingState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<PendingState, PendingState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<PendingState, PendingState>,
              PendingState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
