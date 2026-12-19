import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plant_community_mobile/services/api_service.dart';

/// The API's offline and online behaviour. Firestore offline persistence
/// (the My Plants mirror and outbox) is covered by
/// `test/features/my_plants/` and the emulator round-trip in
/// `integration_test/firestore_emulator_roundtrip_test.dart`.
void main() {
  group('API offline/online behavior (mocked ApiService)', () {
    test('offline API calls throw ApiException', () async {
      final container = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWith((ref) => OfflineApiService()),
        ],
      );
      addTearDown(container.dispose);
      final api = container.read(apiServiceProvider);

      await expectLater(
        () => api.uploadFile(
          '/plant-identification/identify/',
          filePath: '/path/to/image.jpg',
          fieldName: 'image',
        ),
        throwsA(isA<ApiException>()),
      );
    });

    test('online API upload returns identification data', () async {
      final container = ProviderContainer(
        overrides: [
          apiServiceProvider.overrideWith((ref) => OnlineApiService()),
        ],
      );
      addTearDown(container.dispose);
      final api = container.read(apiServiceProvider);

      final response = await api.uploadFile(
        '/plant-identification/identify/',
        filePath: '/path/to/image.jpg',
        fieldName: 'image',
      );

      expect(response.statusCode, 200);
      expect(response.data, isA<Map<String, dynamic>>());
      expect(response.data['plant_name'], isNotNull);
    });
  });
}

/// Mock API service that simulates offline state (no connectivity).
class OfflineApiService extends ApiService {
  OfflineApiService() : super(baseUrl: 'http://localhost:8000/api/v1');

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
    Duration? receiveTimeout,
  }) async {
    await Future.delayed(const Duration(milliseconds: 100));
    throw ApiException('No internet connection');
  }

  @override
  Future<Response> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    await Future.delayed(const Duration(milliseconds: 100));
    throw ApiException('No internet connection');
  }

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    void Function(int sent, int total)? onSendProgress,
    Duration? receiveTimeout,
  }) async {
    await Future.delayed(const Duration(milliseconds: 100));
    throw ApiException('No internet connection');
  }

  @override
  Future<Response> put(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    await Future.delayed(const Duration(milliseconds: 100));
    throw ApiException('No internet connection');
  }

  @override
  Future<Response> patch(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    await Future.delayed(const Duration(milliseconds: 100));
    throw ApiException('No internet connection');
  }

  @override
  Future<Response> delete(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    await Future.delayed(const Duration(milliseconds: 100));
    throw ApiException('No internet connection');
  }
}

/// Mock API service that simulates online state (successful connectivity).
class OnlineApiService extends ApiService {
  OnlineApiService() : super(baseUrl: 'http://localhost:8000/api/v1');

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
    Duration? receiveTimeout,
  }) async {
    await Future.delayed(const Duration(milliseconds: 500));

    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {
        'success': true,
        'plant_name': 'Test Plant',
        'scientific_name': 'Testus plantus',
        'suggestions': [
          {'description': 'A test plant identified online'},
        ],
        'care_instructions': {'watering': 'Water regularly'},
        'confidence': 0.85,
        'source': 'plant_id',
        'cached': false,
      },
    );
  }

  @override
  Future<Response> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    await Future.delayed(const Duration(milliseconds: 200));

    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {'success': true},
    );
  }

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    void Function(int sent, int total)? onSendProgress,
    Duration? receiveTimeout,
  }) async {
    await Future.delayed(const Duration(milliseconds: 200));

    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 201,
      data: {'success': true},
    );
  }

  @override
  Future<Response> put(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    await Future.delayed(const Duration(milliseconds: 200));

    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {'success': true},
    );
  }

  @override
  Future<Response> patch(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    await Future.delayed(const Duration(milliseconds: 200));

    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {'success': true},
    );
  }

  @override
  Future<Response> delete(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    await Future.delayed(const Duration(milliseconds: 200));

    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 204,
      data: null,
    );
  }
}
