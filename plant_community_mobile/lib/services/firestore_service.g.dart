// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'firestore_service.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// Firestore service for offline data persistence and cross-device sync
///
/// This service provides:
/// - Offline data persistence (automatic with Firestore)
/// - Real-time synchronization across devices
/// - User-scoped data isolation
///
/// Collections structure:
/// ```
/// /users/{userId}/
///   ├─ identified_plants/
///   │   ├─ {plantId}/
///   │   │   ├─ id: string
///   │   │   ├─ name: string
///   │   │   ├─ scientificName: string
///   │   │   ├─ imageUrl: string
///   │   │   ├─ timestamp: timestamp
///   │   │   └─ care: array
/// ```
///
/// Usage:
/// ```dart
/// final firestoreService = ref.read(firestoreServiceProvider);
///
/// // Save plant (syncs automatically)
/// await firestoreService.savePlant('userId', plant);
///
/// // Stream plants (works offline with cached data)
/// firestoreService.getPlantsStream('userId').listen(...);
/// ```

@ProviderFor(FirestoreService)
final firestoreServiceProvider = FirestoreServiceProvider._();

/// Firestore service for offline data persistence and cross-device sync
///
/// This service provides:
/// - Offline data persistence (automatic with Firestore)
/// - Real-time synchronization across devices
/// - User-scoped data isolation
///
/// Collections structure:
/// ```
/// /users/{userId}/
///   ├─ identified_plants/
///   │   ├─ {plantId}/
///   │   │   ├─ id: string
///   │   │   ├─ name: string
///   │   │   ├─ scientificName: string
///   │   │   ├─ imageUrl: string
///   │   │   ├─ timestamp: timestamp
///   │   │   └─ care: array
/// ```
///
/// Usage:
/// ```dart
/// final firestoreService = ref.read(firestoreServiceProvider);
///
/// // Save plant (syncs automatically)
/// await firestoreService.savePlant('userId', plant);
///
/// // Stream plants (works offline with cached data)
/// firestoreService.getPlantsStream('userId').listen(...);
/// ```
final class FirestoreServiceProvider
    extends $NotifierProvider<FirestoreService, void> {
  /// Firestore service for offline data persistence and cross-device sync
  ///
  /// This service provides:
  /// - Offline data persistence (automatic with Firestore)
  /// - Real-time synchronization across devices
  /// - User-scoped data isolation
  ///
  /// Collections structure:
  /// ```
  /// /users/{userId}/
  ///   ├─ identified_plants/
  ///   │   ├─ {plantId}/
  ///   │   │   ├─ id: string
  ///   │   │   ├─ name: string
  ///   │   │   ├─ scientificName: string
  ///   │   │   ├─ imageUrl: string
  ///   │   │   ├─ timestamp: timestamp
  ///   │   │   └─ care: array
  /// ```
  ///
  /// Usage:
  /// ```dart
  /// final firestoreService = ref.read(firestoreServiceProvider);
  ///
  /// // Save plant (syncs automatically)
  /// await firestoreService.savePlant('userId', plant);
  ///
  /// // Stream plants (works offline with cached data)
  /// firestoreService.getPlantsStream('userId').listen(...);
  /// ```
  FirestoreServiceProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'firestoreServiceProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$firestoreServiceHash();

  @$internal
  @override
  FirestoreService create() => FirestoreService();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(void value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<void>(value),
    );
  }
}

String _$firestoreServiceHash() => r'ee8eeaa7ddb3161cd07e4a074cfa6fe6b5b569a7';

/// Firestore service for offline data persistence and cross-device sync
///
/// This service provides:
/// - Offline data persistence (automatic with Firestore)
/// - Real-time synchronization across devices
/// - User-scoped data isolation
///
/// Collections structure:
/// ```
/// /users/{userId}/
///   ├─ identified_plants/
///   │   ├─ {plantId}/
///   │   │   ├─ id: string
///   │   │   ├─ name: string
///   │   │   ├─ scientificName: string
///   │   │   ├─ imageUrl: string
///   │   │   ├─ timestamp: timestamp
///   │   │   └─ care: array
/// ```
///
/// Usage:
/// ```dart
/// final firestoreService = ref.read(firestoreServiceProvider);
///
/// // Save plant (syncs automatically)
/// await firestoreService.savePlant('userId', plant);
///
/// // Stream plants (works offline with cached data)
/// firestoreService.getPlantsStream('userId').listen(...);
/// ```

abstract class _$FirestoreService extends $Notifier<void> {
  void build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<void, void>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<void, void>,
              void,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
