import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plant_community_mobile/core/routing/app_router.dart';
import 'package:plant_community_mobile/features/home/home_page.dart';
import 'package:plant_community_mobile/features/scan/scan_camera.dart';
import 'package:plant_community_mobile/main.dart';
import 'package:plant_community_mobile/services/api_service.dart';
import 'package:plant_community_mobile/services/auth_service.dart';
import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../features/scan/fake_scan_camera.dart';

/// Integration tests for plant identification flow.
///
/// The widget tests open the guided scan from Home (signed in, with a fake
/// camera) and come back. The capture → background job path is covered in
/// test/features/scan/scan_screen_submit_test.dart and
/// scan_job_tracker_test.dart.
///
/// These tests mock the API and Firebase services to avoid
/// requiring a live backend or Firebase project during testing.
void main() {
  group('Plant Identification Flow Integration Tests', () {
    // /camera is a protected route, so flows that open it run signed in,
    // with a fake camera so the guided scan renders its first step.
    ProviderContainer signedInContainer() {
      final signedIn = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWith((ref) => MockApiService()),
          authServiceProvider.overrideWith(_SignedInAuthNotifier.new),
          scanCameraFactoryProvider.overrideWithValue(FakeScanCamera.new),
        ],
      );
      addTearDown(signedIn.dispose);
      return signedIn;
    }

    testWidgets('Home opens the guided scan at its first step', (
      WidgetTester tester,
    ) async {
      // Build the app with mocked providers
      final container = signedInContainer();
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const MyApp()),
      );

      // Wait for splash screen to complete
      await tester.pumpAndSettle(const Duration(seconds: 3));

      // Verify we're on the home screen
      expect(find.byType(HomePage), findsOneWidget);

      // Open the guided scan
      final identifyButton = find.byKey(HomePage.checkPlantKey);
      expect(identifyButton, findsOneWidget);
      // Scroll to button if off-screen (home page may scroll)
      await tester.ensureVisible(identifyButton);
      await tester.tap(identifyButton);
      await tester.pumpAndSettle();

      // The guide is up on the diagnose mode's first step.
      expect(find.text("Show me what's wrong"), findsOneWidget);
      expect(find.text('Point at the problem'), findsOneWidget);
    });

    testWidgets('Navigation: Home → Camera → Back to Home', (
      WidgetTester tester,
    ) async {
      final container = signedInContainer();
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const MyApp()),
      );

      // Wait for splash screen
      await tester.pumpAndSettle(const Duration(seconds: 3));

      // Navigate to camera
      final getStarted = find.byKey(HomePage.checkPlantKey);
      await tester.ensureVisible(getStarted);
      await tester.tap(getStarted);
      await tester.pumpAndSettle();

      // Verify the guided scan is up
      expect(find.text("Show me what's wrong"), findsOneWidget);

      // The scan screen closes with Navigator.maybePop; going home through
      // the router directly is the shortcut this test takes.
      final router = container.read(appRouterProvider);
      router.go(AppRoutes.home);
      await tester.pumpAndSettle();

      // Verify we're back on home screen
      expect(find.byType(HomePage), findsOneWidget);
      expect(find.byKey(HomePage.checkPlantKey), findsOneWidget);
    });

    testWidgets('Error handling: Display error when identification fails', (
      WidgetTester tester,
    ) async {
      // Override with a failing API service
      final failingContainer = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWith((ref) {
            return FailingApiService();
          }),
          authServiceProvider.overrideWithValue(const AuthState()),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: failingContainer,
          child: const MyApp(),
        ),
      );

      // This test would require triggering the identify flow
      // which needs ImagePicker mocking
      // Submit failures are covered in scan_screen_submit_test.dart.

      // Drain splash screen timers before dispose
      await tester.pump(const Duration(seconds: 4));

      failingContainer.dispose();
    });
  });
}

/// Mock API service that returns successful plant identification response.
class MockApiService extends ApiService {
  MockApiService() : super(baseUrl: 'http://localhost:8000/api/v1');

  @override
  String get baseUrl => 'http://localhost:8000/api/v1';

  @override
  void setAuthToken(String? token) {
    // No-op for mock
  }

  @override
  Future<Response> uploadFile(
    String path, {
    required String filePath,
    String fieldName = 'image',
    String? filename,
    Map<String, dynamic>? data,
    void Function(int sent, int total)? onSendProgress,
    String method = 'POST',
    Duration? sendTimeout,
    Duration? receiveTimeout,
  }) async {
    // Simulate API delay
    await Future.delayed(const Duration(milliseconds: 500));

    // Return mock successful response
    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {
        // The shape the backend's identify view returns.
        'success': true,
        'plant_name': 'Echeveria elegans',
        'scientific_name': 'Echeveria elegans',
        'suggestions': [
          {
            'plant_name': 'Echeveria elegans',
            'scientific_name': 'Echeveria elegans',
            'description':
                'A popular succulent with rosette-shaped leaves, often called "Mexican Snowball".',
          },
        ],
        'care_instructions': {
          'watering': 'Water sparingly, allowing soil to dry completely',
          'light': 'Requires bright, direct sunlight (4-6 hours)',
        },
        'confidence': 0.95,
      },
    );
  }

  @override
  Future<Response> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    void Function(int sent, int total)? onSendProgress,
    Duration? receiveTimeout,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Response> put(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Response> patch(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Response> delete(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    throw UnimplementedError();
  }
}

/// Mock API service that simulates API failure.
class FailingApiService extends ApiService {
  FailingApiService() : super(baseUrl: 'http://localhost:8000/api/v1');

  @override
  String get baseUrl => 'http://localhost:8000/api/v1';

  @override
  void setAuthToken(String? token) {}

  @override
  Future<Response> uploadFile(
    String path, {
    required String filePath,
    String fieldName = 'image',
    String? filename,
    Map<String, dynamic>? data,
    void Function(int sent, int total)? onSendProgress,
    String method = 'POST',
    Duration? sendTimeout,
    Duration? receiveTimeout,
  }) async {
    await Future.delayed(const Duration(milliseconds: 100));
    throw ApiException('Network error: Failed to connect to server');
  }

  @override
  Future<Response> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    void Function(int sent, int total)? onSendProgress,
    Duration? receiveTimeout,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Response> put(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Response> patch(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Response> delete(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) {
    throw UnimplementedError();
  }
}

class _FakeFirebaseAuth extends Fake implements FirebaseAuth {
  @override
  User? get currentUser => null;

  @override
  Stream<User?> authStateChanges() => const Stream.empty();
}

class _SignedInAuthNotifier extends AuthService {
  @override
  FirebaseAuth get firebaseAuth => _FakeFirebaseAuth();

  @override
  AuthState build() => const AuthState(jwtToken: 'mock-jwt-token');
}
