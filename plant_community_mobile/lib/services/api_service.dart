import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Centralized HTTP client service for Django backend communication.
///
/// This service provides:
/// - Automatic authentication header injection
/// - Request/response logging in debug mode
/// - Comprehensive error handling (401, 429, 5xx)
/// - Retry logic with exponential backoff
/// - Timeout configuration
/// - Multipart file upload support
///
/// Usage:
/// ```dart
/// final apiService = ref.read(apiServiceProvider);
/// final response = await apiService.get('/plant-identification/');
/// ```
class ApiService {
  static const int _maxRetryAttempts = 3;
  static const String _retryAttemptKey = 'api_retry_attempt';
  static const String retryUnsafeRequestKey = 'retry_unsafe_request';

  /// Request-extra flag: a 401 on this request never signs the user out, not
  /// even after a refused refresh. It still refreshes the token and re-sends
  /// the request once, unless [skipAuthRefreshKey] is also set (todo 498).
  /// Set on sign-out's own best-effort FCM clear, which must still reach the
  /// server when the access token expired while the app sat idle.
  static const String skipSessionExpiryKey = 'skip_session_expiry';

  /// Request-extra flag: a 401 on this request gets no silent token refresh.
  /// Set on the Firebase token exchange, which IS the refresh (todo 462):
  /// refreshing a failed refresh would only repeat it. On its own it goes
  /// straight to the session-expired flow; with [skipSessionExpiryKey] the
  /// 401 is only passed to the caller.
  static const String skipAuthRefreshKey = 'skip_auth_refresh';

  /// Request-extra flag: send this request with no `Authorization` header,
  /// even while a bearer token is set. Set on the refresh's token exchange,
  /// which trusts only the Firebase token in its body. The exchange view runs
  /// no authenticator now (`@authentication_classes([])`, todo 498), so a
  /// stale bearer no longer 401s it; omitting the header is the client half
  /// of that, and keeps the expired token off the wire (todo 462).
  static const String omitAuthHeaderKey = 'omit_auth_header';

  /// Set on a request once it has been retried after a refresh, so a second
  /// 401 signs out instead of refreshing again.
  static const String _authRetriedKey = 'auth_retried';

  /// The [_authEpoch] the request went out under, so a 401 can tell "my
  /// token is stale, someone already refreshed it" from "the current token is
  /// rejected". An epoch, not the token: LogInterceptor prints `extra` in
  /// debug builds, and the bearer token must never reach a log.
  static const String _sentEpochKey = 'auth_epoch';

  /// The [_authSession] the request went out under. A 401 for a request from
  /// an ended session (sign-out, user switch) is never retried under the new
  /// session's token, and never refreshes or signs anyone out.
  static const String _sentSessionKey = 'auth_session';

  /// The header carrying the member's forum unlock tokens (spec §7.4).
  static const String forumUnlockHeader = 'X-Forum-Unlock';

  /// The server reads only the first 20 tokens of [forumUnlockHeader].
  static const int maxForumUnlockTokens = 20;

  final Dio _dio;
  final String baseUrl;
  String? _authToken;

  /// Sent as [forumUnlockHeader] on signed-in forum and events calls.
  /// Credentials: never log them, and never put them in `extra`, which
  /// LogInterceptor prints in debug builds.
  List<String> _forumUnlockTokens = const [];

  /// Bumped on every token change.
  int _authEpoch = 0;

  /// One session is one signed-in user. Every [setAuthToken] call starts a
  /// new one, whether it clears the token or sets it, so a sign-in path that
  /// sets a token without clearing first still cannot inherit the last
  /// user's requests (todo 498). Only [replaceAuthToken] (a refresh, or the
  /// JWT of a sign-in that cleared first) keeps the session, and [endSession]
  /// ends it while the token stays set.
  int _authSession = 0;

  /// True only inside [replaceAuthToken], so its call to [setAuthToken] (the
  /// one place the token changes, and what test fakes override) keeps the
  /// session.
  bool _replacingToken = false;

  Future<void> Function()? _onSessionExpired;
  Future<String?> Function()? _onRefreshAccessToken;

  /// The one refresh every concurrent 401 of the current session waits on
  /// (todo 462). Forgotten when the session ends, so the next user's first
  /// 401 starts a refresh of its own instead of joining the last user's
  /// (todo 498).
  Future<_RefreshOutcome>? _refreshInFlight;

  /// The session [_expiryInFlight] signs out, so every 401 of one session
  /// shares a single sign-out (todo 498).
  int? _expiringSession;
  Future<void>? _expiryInFlight;

  ApiService({required this.baseUrl, String? authToken})
    : _authToken = authToken,
      _dio = Dio(
        BaseOptions(
          baseUrl: baseUrl,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 30),
          sendTimeout: const Duration(seconds: 30),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
        ),
      ) {
    _setupInterceptors();
  }

  /// Configure Dio interceptors for logging and error handling
  void _setupInterceptors() {
    // Add auth token to all requests if available
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          options.extra[_sentEpochKey] = _authEpoch;
          options.extra[_sentSessionKey] = _authSession;
          if (options.extra[omitAuthHeaderKey] == true) {
            options.headers.remove('Authorization');
          } else if (_authToken != null) {
            options.headers['Authorization'] = 'Bearer $_authToken';
          }
          _applyForumUnlockHeader(options);
          return handler.next(options);
        },
      ),
    );

    // Add logging interceptor in debug mode only
    if (kDebugMode) {
      _dio.interceptors.add(
        LogInterceptor(
          requestBody: false,
          responseBody: false,
          requestHeader: false,
          responseHeader: false,
          error: true,
          logPrint: (obj) => debugPrint('[API] $obj'),
        ),
      );
    }

    // Add error handling interceptor
    _dio.interceptors.add(
      InterceptorsWrapper(
        onError: (error, handler) async {
          final statusCode = error.response?.statusCode;

          if (kDebugMode) {
            debugPrint(
              '[API ERROR] Status: $statusCode, Path: ${error.requestOptions.path}',
            );
            debugPrint('[API ERROR] Message: ${error.message}');
          }

          // Handle specific error cases
          switch (statusCode) {
            case 401:
              return _recoverFromUnauthorized(error, handler);

            case 429:
              // Rate limited - extract retry-after header
              final retryAfter = error.response?.headers['retry-after']?.first;
              if (kDebugMode) {
                debugPrint(
                  '[API ERROR] 429 Rate Limited - Retry after: $retryAfter seconds',
                );
              }
              break;

            case 500:
            case 502:
            case 503:
            case 504:
              // Server error - implement retry with backoff
              if (kDebugMode) {
                debugPrint(
                  '[API ERROR] $statusCode Server Error - Consider retry',
                );
              }
              break;
          }

          if (shouldRetry(error)) {
            try {
              final response = await _retry(error);
              return handler.resolve(response);
            } on DioException catch (retryError) {
              return handler.next(retryError);
            }
          }

          return handler.next(error);
        },
      ),
    );
  }

  /// Set OR remove `X-Forum-Unlock` on every pass: a retry and the 401
  /// re-send bring the same [RequestOptions] back through here, and must not
  /// re-send a header from before a sign-out or a dropped token.
  ///
  /// For the forum's calls and the events API's own: an event's thread can be
  /// started, and is told of, in a forum the member has unlocked.
  ///
  /// Only to this service's own origin (scheme, host and port of [baseUrl]):
  /// dio ignores `baseUrl` for an absolute path, so a path check alone would
  /// hand the tokens to any host whose URL contains `/forum/` or `/events/`.
  void _applyForumUnlockHeader(RequestOptions options) {
    final uri = options.uri;
    final path = uri.path;
    final send =
        _forumUnlockTokens.isNotEmpty &&
        options.headers['Authorization'] != null &&
        _isApiOrigin(uri) &&
        (path.contains('/forum/') && !path.contains('/forum/sync/') ||
            path.startsWith(_eventsPath));
    if (send) {
      options.headers[forumUnlockHeader] = _forumUnlockTokens.join(',');
    } else {
      options.headers.remove(forumUnlockHeader);
    }
  }

  late final Uri _baseUri = Uri.parse(baseUrl);

  /// The root of the events API, under the path of [baseUrl].
  late final String _eventsPath =
      '${_baseUri.path.replaceFirst(RegExp(r'/+$'), '')}/events/';

  bool _isApiOrigin(Uri uri) =>
      uri.scheme == _baseUri.scheme &&
      uri.host == _baseUri.host &&
      uri.port == _baseUri.port;

  @visibleForTesting
  bool shouldRetry(DioException error) {
    final statusCode = error.response?.statusCode;
    // 429 is intentionally excluded from retry: the server has explicitly asked
    // the client to back off. Retrying a non-idempotent mutation (create post /
    // topic, image upload) on a 429 can create duplicate records (todo 110). The
    // 429 is surfaced to the caller instead; manual retry after the rate window
    // resets is the correct UX.
    final retryableStatus =
        statusCode == 500 ||
        statusCode == 502 ||
        statusCode == 503 ||
        statusCode == 504;

    if (!retryableStatus) {
      return false;
    }

    final requestOptions = error.requestOptions;
    final attempt = requestOptions.extra[_retryAttemptKey] as int? ?? 0;
    if (attempt >= _maxRetryAttempts) {
      return false;
    }

    return _isSafelyRetryable(requestOptions);
  }

  bool _isSafelyRetryable(RequestOptions requestOptions) {
    final method = requestOptions.method.toUpperCase();
    if (method == 'GET' || method == 'HEAD' || method == 'OPTIONS') {
      return true;
    }

    return requestOptions.extra[retryUnsafeRequestKey] == true;
  }

  Future<Response<dynamic>> _retry(DioException error) async {
    final requestOptions = error.requestOptions;
    final nextAttempt =
        (requestOptions.extra[_retryAttemptKey] as int? ?? 0) + 1;
    requestOptions.extra[_retryAttemptKey] = nextAttempt;

    final delay = _retryDelay(error, nextAttempt);
    if (kDebugMode) {
      debugPrint(
        '[API RETRY] Attempt $nextAttempt/$_maxRetryAttempts for '
        '${requestOptions.method} ${requestOptions.path} after ${delay.inMilliseconds}ms',
      );
    }

    await Future<void>.delayed(delay);
    return _dio.fetch<dynamic>(requestOptions);
  }

  Duration _retryDelay(DioException error, int attempt) {
    final retryAfter = error.response?.headers['retry-after']?.first;
    final retryAfterSeconds = retryAfter == null
        ? null
        : int.tryParse(retryAfter);
    if (retryAfterSeconds != null && retryAfterSeconds > 0) {
      return Duration(seconds: retryAfterSeconds.clamp(1, 30));
    }

    final baseDelayMs = 250 * (1 << (attempt - 1));
    return Duration(milliseconds: baseDelayMs.clamp(250, 2000));
  }

  /// A 401 first tries to recover silently: refresh the access token, then
  /// re-send the request once, with its body intact (todo 462). Only a
  /// refused refresh, or a second 401 on the re-sent request, signs the user
  /// out. A refresh that fails for a transient reason (offline, timeout, 5xx,
  /// 429) leaves them signed in and fails the request with that reason, so
  /// the next 401 tries again (todo 498, owner decision).
  Future<void> _recoverFromUnauthorized(
    DioException error,
    ErrorInterceptorHandler handler,
  ) async {
    final options = error.requestOptions;
    // Sent under a session that has since ended: re-sending it would act as
    // whoever is signed in now, and its 401 says nothing about their token.
    if (options.extra[_sentSessionKey] != _authSession) {
      if (kDebugMode) {
        debugPrint('[API AUTH] 401 from an ended session; not retried');
      }
      return handler.next(error);
    }
    if (_onRefreshAccessToken == null ||
        options.extra[skipAuthRefreshKey] == true ||
        options.extra[_authRetriedKey] == true) {
      await _expireSession(options);
      return handler.next(error);
    }

    // A request that went out with a token which has since been replaced
    // (a concurrent 401 already refreshed it) retries with the new one
    // rather than refreshing again.
    final tokenReplacedSinceSent =
        options.extra[_sentEpochKey] != _authEpoch && _authToken != null;
    if (!tokenReplacedSinceSent) {
      final outcome = await _refreshAccessTokenOnce();
      // A sign-out or user switch overtook the refresh: nothing to retry, and
      // nobody to sign out.
      if (options.extra[_sentSessionKey] != _authSession) {
        return handler.next(error);
      }
      switch (outcome) {
        case _Refreshed():
          break;
        case _Refused():
          await _expireSession(options);
          return handler.next(error);
        case _Unavailable(:final reason):
          // Surfaced as the refresh's own failure (a 503, a 429, no
          // network), which handleDioException passes through as is, not as
          // the 401's "Your session has expired".
          return handler.next(
            DioException(
              requestOptions: options,
              type: DioExceptionType.unknown,
              error: reason,
              message: reason.message,
            ),
          );
        case _Superseded():
          // Reached when the refresher reports it was overtaken
          // ([RefreshSupersededException]: the Firebase user changed or
          // signed out under it), even if the API session has not ended yet
          // (todo 500). Nobody to sign out. But when this request's session
          // is still current and its token was replaced meanwhile, whatever
          // overtook the refresh installed a token for this same session:
          // re-send with it, like any request whose token was replaced since
          // it was sent (todo 567 finding 9).
          final replacedMeanwhile =
              options.extra[_sentEpochKey] != _authEpoch && _authToken != null;
          if (!replacedMeanwhile) {
            return handler.next(error);
          }
      }
    }

    options.extra[_authRetriedKey] = true;
    // A multipart body is a one-shot stream: Dio refuses to send the same
    // FormData twice, so re-send a clone (the photo, not a lost input).
    final data = options.data;
    if (data is FormData) {
      options.data = data.clone();
    }
    if (kDebugMode) {
      debugPrint(
        '[API AUTH] Retrying ${options.method} ${options.path} after refresh',
      );
    }
    try {
      // fetch() re-runs onRequest, which attaches the fresh bearer token.
      final response = await _dio.fetch<dynamic>(options);
      return handler.resolve(response);
    } on DioException catch (retryError) {
      return handler.next(retryError);
    }
  }

  /// Every 401 of the current session that arrives while a refresh is
  /// running waits on that same refresh, so N concurrent 401s cost one token
  /// exchange.
  Future<_RefreshOutcome> _refreshAccessTokenOnce() {
    final running = _refreshInFlight;
    if (running != null) {
      return running;
    }
    late final Future<_RefreshOutcome> refresh;
    refresh = _runRefresh(_authSession).whenComplete(() {
      // A session change may already have replaced it with the next user's.
      if (identical(_refreshInFlight, refresh)) {
        _refreshInFlight = null;
      }
    });
    return _refreshInFlight = refresh;
  }

  Future<_RefreshOutcome> _runRefresh(int session) async {
    String? token;
    try {
      token = await _onRefreshAccessToken?.call();
    } on RefreshSupersededException {
      // The refresher was overtaken (todo 500 finding 2): not a refusal, so
      // nobody is signed out.
      return const _Superseded();
    } on Exception catch (error) {
      if (kDebugMode) {
        debugPrint('[API AUTH] Token refresh failed, not refused: $error');
      }
      return _refreshFailed(session);
    } catch (error, stack) {
      // An Error (TypeError, StateError) is a bug in the refresher, not an
      // outage (todo 500 finding 7). The user still stays signed in, but it
      // is reported as the bug it is instead of passing as "try again".
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'api_service',
          context: ErrorDescription('while refreshing the access token'),
        ),
      );
      return _refreshFailed(session);
    }

    // A token refreshed for the old user must not be installed for the new
    // one.
    if (_authSession != session) {
      return const _Superseded();
    }

    if (token == null) {
      return const _Refused();
    }
    if (token != _authToken) {
      replaceAuthToken(token);
    }
    return const _Refreshed();
  }

  /// A refresh that failed for a reason that may pass. Reported to the caller
  /// as its own error, never as the exchange's status (todo 500 finding 5):
  /// a 429 from the exchange's per-IP limit must not read as the endpoint's
  /// own rate limit ("Too many diagnoses in a row"), nor a 503 as that
  /// endpoint's outage.
  _RefreshOutcome _refreshFailed(int session) {
    // An explicit sign-out or a user switch while the refresh ran is not a
    // failure the user needs to hear about.
    if (_authSession != session) {
      return const _Superseded();
    }
    return _Unavailable(
      ApiException(
        'Could not renew your session right now. Please try again in a '
        'moment.',
        code: sessionRefreshUnavailableCode,
      ),
    );
  }

  /// Sign out after an unrecoverable 401 on a request sent under the current
  /// session. Every 401 of one session shares one sign-out, however many
  /// arrive at once (todo 498). A request marked [skipSessionExpiryKey]
  /// never signs out.
  Future<void> _expireSession(RequestOptions options) async {
    if (options.extra[skipSessionExpiryKey] == true) {
      if (kDebugMode) {
        debugPrint(
          '[API AUTH] 401 on a sign-out-exempt request; not signed out',
        );
      }
      return;
    }
    // With no handler there is nothing to run, and recording the session
    // would make every later 401 of it a no-op, even once a handler is set
    // (todo 500 finding 9).
    if (_onSessionExpired == null) {
      return;
    }
    final session = options.extra[_sentSessionKey] as int?;
    if (session == _expiringSession) {
      return _expiryInFlight ?? Future<void>.value();
    }
    if (kDebugMode) {
      debugPrint('[API ERROR] 401 Unauthorized - session expired');
    }
    _expiringSession = session;
    final expiry = _handleSessionExpired();
    _expiryInFlight = expiry;
    await expiry;
    if (identical(_expiryInFlight, expiry)) {
      _expiryInFlight = null;
    }
  }

  Future<void> _handleSessionExpired() async {
    final onSessionExpired = _onSessionExpired;
    if (onSessionExpired == null) {
      return;
    }

    try {
      await onSessionExpired();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('[API AUTH] Session-expired handler failed: $error');
      }
    }
  }

  /// Whether a bearer token is installed, so a request would be sent signed
  /// in. The account profile checks it before fetching: with none, that GET
  /// would go out anonymous, 401, and land over a cleared profile as a
  /// retrying error (todo 558 finding 1).
  bool get hasAuthToken => _authToken != null;

  /// The bearer token every request carries, including after a silent
  /// refresh. The forum topic socket reads it for its `Authorization` header
  /// (live replies, slice 4). Never log it, put it in a URL, or put it in an
  /// error message.
  String? get authToken => _authToken;

  /// Set or clear the bearer token for a sign-in or sign-out.
  ///
  /// Either way this starts a new session (todo 498): a 401 on a request sent
  /// before it is never refreshed, re-sent with this token, or turned into a
  /// sign-out. A refreshed token for the same user goes through
  /// [replaceAuthToken] instead.
  void setAuthToken(String? token) {
    _authToken = token;
    _authEpoch++;
    if (!_replacingToken) {
      _startNewSession();
    }
  }

  /// Install a token for the session already under way, keeping it: a
  /// refreshed token for the same user, so the 401s waiting on the refresh
  /// re-send their requests with it, or the JWT of a sign-in that opened its
  /// session with `setAuthToken(null)` first.
  void replaceAuthToken(String token) {
    _replacingToken = true;
    try {
      setAuthToken(token);
    } finally {
      _replacingToken = false;
    }
  }

  /// End the signed-in session but keep the token for now. `signOut()` calls
  /// this first: its FCM clear still needs the bearer, but from here on a
  /// refresh that was running, or a 401 on a request already sent, is
  /// overtaken by the sign-out and never reports an expired session (todo
  /// 498).
  void endSession() => _startNewSession();

  void _startNewSession() {
    _authSession++;
    _refreshInFlight = null;
  }

  /// The forum unlock tokens to send (the first [maxForumUnlockTokens]) on
  /// every signed-in request to the events API and to `/forum/`, but for
  /// `/forum/sync/`, so an unlocked forum never reaches the offline copy.
  /// Empty sends none.
  void setForumUnlockTokens(Iterable<String> tokens) {
    _forumUnlockTokens = List.unmodifiable(
      tokens.where((t) => t.isNotEmpty).take(maxForumUnlockTokens),
    );
  }

  /// Bumped by [endForumUnlockSession]: the forum unlocks provider stops
  /// sending and saving tokens under an ended session.
  int get forumUnlockSession => _forumUnlockSession;
  int _forumUnlockSession = 0;

  /// Sign-out: send no unlock token from now on, and end the session the
  /// unlocks were kept under, so nothing still running re-installs them.
  void endForumUnlockSession() {
    _forumUnlockSession++;
    _forumUnlockTokens = const [];
  }

  /// What [setForumUnlockTokens] last installed: what the next signed-in
  /// forum request sends. Credentials: never log them.
  List<String> get forumUnlockTokens => _forumUnlockTokens;

  /// The underlying client, for tests that swap its transport.
  @visibleForTesting
  Dio get dioForTesting => _dio;

  /// Register a callback that clears local auth state after failed recovery.
  void setSessionExpiredHandler(Future<void> Function()? onSessionExpired) {
    _onSessionExpired = onSessionExpired;
  }

  /// Register the callback that gets a fresh access token after a 401.
  ///
  /// It returns the new token, or `null` only when the server definitely
  /// refused the session, which signs the user out. It THROWS for anything
  /// transient (offline, timeout, 5xx, 429): the user stays signed in, the
  /// request fails with a `session_refresh_unavailable` [ApiException], and
  /// the next 401 tries again (todo 498). It throws
  /// [RefreshSupersededException] when it was overtaken (a sign-out or a user
  /// switch under it): nobody is signed out (todo 500). Unset, a 401 signs
  /// out directly.
  void setAccessTokenRefresher(Future<String?> Function()? refresher) {
    _onRefreshAccessToken = refresher;
  }

  /// GET request
  ///
  /// Example:
  /// ```dart
  /// final response = await apiService.get('/calendar/api/my-plants/');
  /// ```
  Future<Response> get(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.get(
        path,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw handleDioException(e);
    }
  }

  /// POST request
  ///
  /// Example:
  /// ```dart
  /// final response = await apiService.post(
  ///   '/plant-identification/identify/',
  ///   data: {'image_url': imageUrl},
  /// );
  /// ```
  Future<Response> post(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    void Function(int sent, int total)? onSendProgress,
    Duration? receiveTimeout,
  }) async {
    try {
      return await _dio.post(
        path,
        data: data,
        queryParameters: queryParameters,
        onSendProgress: onSendProgress,
        options: receiveTimeout == null
            ? options
            : (options ?? Options()).copyWith(receiveTimeout: receiveTimeout),
      );
    } on DioException catch (e) {
      throw handleDioException(e);
    }
  }

  /// PATCH request
  ///
  /// Example:
  /// ```dart
  /// final response = await apiService.patch(
  ///   '/users/profile/',
  ///   data: {'display_name': 'New Name'},
  /// );
  /// ```
  Future<Response> patch(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.patch(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw handleDioException(e);
    }
  }

  /// DELETE request
  ///
  /// Example:
  /// ```dart
  /// final response = await apiService.delete('/calendar/api/plants/$plantId/');
  /// ```
  Future<Response> delete(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.delete(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw handleDioException(e);
    }
  }

  /// PUT request
  ///
  /// Example:
  /// ```dart
  /// final response = await apiService.put(
  ///   '/calendar/api/care-tasks/$taskId/',
  ///   data: {'completed': true},
  /// );
  /// ```
  Future<Response> put(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    try {
      return await _dio.put(
        path,
        data: data,
        queryParameters: queryParameters,
        options: options,
      );
    } on DioException catch (e) {
      throw handleDioException(e);
    }
  }

  /// Upload file using multipart form data
  ///
  /// This is specifically designed for image uploads to Django backend.
  /// The Django backend expects a field named 'image' for plant identification.
  ///
  /// Example:
  /// ```dart
  /// final response = await apiService.uploadFile(
  ///   '/plant-identification/identify/',
  ///   filePath: '/path/to/image.jpg',
  ///   data: {'latitude': 37.7749, 'longitude': -122.4194},
  /// );
  /// ```
  ///
  /// [filename] overrides the part's filename, which defaults to the path's
  /// basename. [receiveTimeout] overrides the client's 30 s default for this
  /// one request: a synchronous analysis upload (diagnose, identify) can take
  /// longer than that on the server ([slowAnalysisReceiveTimeout], todo 461).
  /// [sendTimeout] does the same for the sending, which has 30 s for the whole
  /// file.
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
    try {
      final formData = FormData.fromMap({
        fieldName: await MultipartFile.fromFile(
          filePath,
          filename: filename ?? filePath.split('/').last,
        ),
        ...?data,
      });

      return await _dio.request(
        path,
        data: formData,
        onSendProgress: onSendProgress,
        options: Options(
          method: method,
          headers: {'Content-Type': 'multipart/form-data'},
          sendTimeout: sendTimeout,
          receiveTimeout: receiveTimeout,
        ),
      );
    } on DioException catch (e) {
      throw handleDioException(e);
    }
  }

  /// Convert DioException to user-friendly error message
  @visibleForTesting
  Exception handleDioException(DioException e) {
    // A 401 whose refresh failed for a transient reason carries that
    // failure, already in its final form (todo 498). Matched by its code, so
    // an ApiException some other interceptor wrapped is not mistaken for it
    // (todo 500 finding 11).
    final carried = e.error;
    if (carried is ApiException &&
        carried.code == sessionRefreshUnavailableCode) {
      return carried;
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return ApiException(
          'Connection timeout. Please check your internet connection.',
          statusCode: null,
          connectivity: true,
        );

      case DioExceptionType.connectionError:
        // Dio 5 reports a refused or unreachable host this way, not as
        // `unknown` (todo 500 finding 5).
        return ApiException(
          'No internet connection. Please check your network.',
          statusCode: null,
          connectivity: true,
        );

      case DioExceptionType.badResponse:
        final statusCode = e.response?.statusCode;
        String message;
        // A JSON object is what our views answer; anything else (an HTML
        // page from a proxy or a WAF) is not their verdict (todo 500 F8).
        final unstructured = e.response?.data is! Map<String, dynamic>;

        if (statusCode == 401) {
          return ApiException(
            'Your session has expired. Please sign in again.',
            statusCode: statusCode,
            unstructured: unstructured,
          );
        }

        // The generic copy stays for 429 and 5xx, but a JSON envelope's
        // `code` and body ride along so a caller can act on them (the scan
        // job API's allowance_exhausted / plant_id_busy).
        final envelope = e.response?.data is Map<String, dynamic>
            ? e.response!.data as Map<String, dynamic>
            : null;
        final envelopeCode = envelope?['code'];

        if (statusCode == 429) {
          final retryAfter = e.response?.headers['retry-after']?.first;
          return ApiException(
            'Too many requests. Please wait a moment and try again.',
            statusCode: statusCode,
            code: envelopeCode is String ? envelopeCode : null,
            body: envelope,
            retryAfterSeconds: retryAfter == null
                ? null
                : int.tryParse(retryAfter.trim()),
          );
        }

        if (statusCode != null && statusCode >= 500) {
          return ApiException(
            'The server is temporarily unavailable. Please try again shortly.',
            statusCode: statusCode,
            code: envelopeCode is String ? envelopeCode : null,
            body: envelope,
          );
        }

        // Try to extract error message from response data.
        // Canonical shape: {error: true, message: "...", code: "...", status_code: N}
        // Legacy DRF shape: {detail: "..."}
        // message wins over detail to match the canonical contract; detail is fallback for
        // plain DRF responses that have no message field.
        final responseData = e.response?.data;
        if (responseData is Map<String, dynamic>) {
          message =
              responseData['message']?.toString() ??
              responseData['detail']?.toString() ??
              (responseData['error'] is String
                  ? responseData['error'] as String
                  : null) ??
              e.response?.statusMessage ??
              'Request failed with status $statusCode';
        } else if (responseData is String) {
          message = responseData;
        } else {
          message =
              e.response?.statusMessage ??
              'Request failed with status $statusCode';
        }

        final code = responseData is Map<String, dynamic>
            ? responseData['code']
            : null;
        return ApiException(
          message,
          statusCode: statusCode,
          code: code is String ? code : null,
          unstructured: unstructured,
          body: envelope,
        );

      case DioExceptionType.cancel:
        return ApiException('Request was cancelled', statusCode: null);

      case DioExceptionType.unknown:
        if (e.error.toString().contains('SocketException')) {
          return ApiException(
            'No internet connection. Please check your network.',
            statusCode: null,
            connectivity: true,
          );
        }
        return ApiException(
          e.message ?? 'An unknown error occurred',
          statusCode: null,
        );

      default:
        return ApiException('An unexpected error occurred', statusCode: null);
    }
  }
}

/// Receive timeout for an upload the server analyses before it answers
/// (todo 461, owner decision 2026-10-10). The client default is 30 s, but the
/// server's plant.health call alone may take 60 s
/// (`plant_health_service.py`), and identify runs Plant.id (35 s) before its
/// PlantNet fallback (20 s). Timing out first told the user "unavailable"
/// while the server finished, billed and stored the result, and a retry spent
/// the rate limit again. Only these uploads get it; every other request keeps
/// the 30 s default.
const Duration slowAnalysisReceiveTimeout = Duration(seconds: 90);

/// Custom exception for API errors
///
/// This exception includes both a user-friendly message and
/// the HTTP status code for programmatic error handling.
class ApiException implements Exception {
  final String message;
  final int? statusCode;

  /// The response body's machine-readable `code`, when it has one (e.g. the
  /// token exchange's 409 `unverified_account`).
  final String? code;

  /// True when an error response's body was not a JSON object: not an answer
  /// from one of our views, but e.g. an HTML page from a proxy or a WAF. The
  /// token refresh never treats such a 401/403 as a refusal (todo 500).
  final bool unstructured;

  /// The error response's JSON body, when it was an object: the envelope's
  /// extra fields (`job_id`, `kind`, `limit`, `resets_at`).
  final Map<String, dynamic>? body;

  /// A 429's `Retry-After`, in seconds, when the header is a whole number of
  /// seconds (the HTTP-date form is not read).
  final int? retryAfterSeconds;

  /// True when no response came back because the device could not reach
  /// the server: a connection error or a timeout. Not set for a cancel, an
  /// unknown failure or a refresh that could not run, which also have no
  /// [statusCode] but are not "you're offline".
  final bool connectivity;

  ApiException(
    this.message, {
    this.statusCode,
    this.code,
    this.unstructured = false,
    this.body,
    this.connectivity = false,
    this.retryAfterSeconds,
  });

  @override
  String toString() => statusCode != null
      ? 'ApiException($statusCode): $message'
      : 'ApiException: $message';
}

/// [ApiException.code] of a request whose 401 could not be recovered because
/// the token refresh failed for a reason that may pass (todo 500 finding 5).
const String sessionRefreshUnavailableCode = 'session_refresh_unavailable';

/// Thrown by an access-token refresher that was overtaken: the signed-in
/// user changed or signed out while it ran (todo 500 finding 2). ApiService
/// then neither re-sends the request nor signs anyone out. Returning `null`
/// instead would read as a refusal and sign out whoever is current.
class RefreshSupersededException implements Exception {
  const RefreshSupersededException();

  @override
  String toString() => 'RefreshSupersededException';
}

/// What one token refresh came to, for every 401 waiting on it (todo 498).
sealed class _RefreshOutcome {
  const _RefreshOutcome();
}

/// A new token is installed: re-send the request.
final class _Refreshed extends _RefreshOutcome {
  const _Refreshed();
}

/// The server definitely refused the session: sign out.
final class _Refused extends _RefreshOutcome {
  const _Refused();
}

/// The refresh failed for a reason that may pass (offline, timeout, 5xx,
/// 429): stay signed in and fail the request with [reason].
final class _Unavailable extends _RefreshOutcome {
  const _Unavailable(this.reason);

  final ApiException reason;
}

/// A sign-out or user switch overtook the refresh: neither.
final class _Superseded extends _RefreshOutcome {
  const _Superseded();
}

/// Riverpod provider for ApiService
///
/// This provider creates a singleton instance of ApiService
/// that can be injected into any widget or service.
///
/// The base URL is loaded from --dart-define for environment-specific
/// configuration.
final apiServiceProvider = Provider<ApiService>((ref) {
  // Load base URL from --dart-define.
  // Default to localhost for development if not set.
  const dartDefinedBaseUrl = String.fromEnvironment('API_BASE_URL');
  if (dartDefinedBaseUrl.isEmpty && kReleaseMode) {
    throw StateError(
      'Missing API_BASE_URL. Pass --dart-define=API_BASE_URL=... for release builds.',
    );
  }
  final baseUrl = dartDefinedBaseUrl.isNotEmpty
      ? dartDefinedBaseUrl
      : 'http://localhost:8000/api/v1';

  if (kDebugMode) {
    debugPrint('[API] Initializing ApiService with baseUrl: $baseUrl');
  }

  // Auth token will be set by AuthService after login
  return ApiService(baseUrl: baseUrl, authToken: null);
});
