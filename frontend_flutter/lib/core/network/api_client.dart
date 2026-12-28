import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../offline/connectivity_service.dart';
import '../offline/offline_database_service.dart';
import 'http_adapter_config.dart';

final apiClientProvider = Provider<ApiClient>((ref) {
  final connectivity = ref.watch(connectivityServiceProvider);
  final offlineDb = ref.watch(offlineDatabaseServiceProvider);
  return ApiClient(
    connectivityService: connectivity,
    offlineDb: offlineDb,
  );
});

/// Authoritatively resolves the default backend API base URL with environment isolation.
///
/// Security & Isolation Invariants:
/// 1. Compile-time explicit `API_BASE_URL` (e.g. `--dart-define=API_BASE_URL=...`)
///    always takes top priority across all platforms.
/// 2. Local debug builds (`!kReleaseMode`) NEVER default to live production:
///    - Web debug (`kIsWeb` on localhost / 127.0.0.1 or `!kReleaseMode`): defaults to `http://localhost:8000`.
///    - Android emulator debug (`TargetPlatform.android`): defaults to `http://10.0.2.2:8000`.
///    - iOS / Desktop debug: defaults to `http://localhost:8000`.
/// 3. Release builds (`kReleaseMode`):
///    - Web: defaults to hosting origin (`Uri.base.origin`), or fallback if empty.
///    - Mobile APK / App: defaults to production cloud backend (`https://icare-app.onrender.com`).
String resolveDefaultApiUrl({
  String? baseUrl,
  bool? isWebOverride,
  bool? isReleaseOverride,
  TargetPlatform? platformOverride,
  String? webOriginOverride,
  String? webHostOverride,
}) {
  if (baseUrl != null && baseUrl.isNotEmpty) {
    return baseUrl;
  }

  const envBaseUrl = String.fromEnvironment('API_BASE_URL', defaultValue: '');
  if (envBaseUrl.isNotEmpty) {
    return envBaseUrl;
  }

  final isWeb = isWebOverride ?? kIsWeb;
  final isRelease = isReleaseOverride ?? kReleaseMode;
  final platform = platformOverride ?? defaultTargetPlatform;

  if (isWeb) {
    String origin = webOriginOverride ?? '';
    if (origin.isEmpty) {
      try {
        if (Uri.base.hasScheme && (Uri.base.scheme == 'http' || Uri.base.scheme == 'https')) {
          origin = Uri.base.origin;
        }
      } catch (_) {
        origin = '';
      }
    }
    String host = webHostOverride ?? '';
    if (host.isEmpty) {
      try {
        host = Uri.base.host.toLowerCase();
      } catch (_) {
        host = '';
      }
    } else {
      host = host.toLowerCase();
    }
    final isLocalHost = host == 'localhost' || host == '127.0.0.1';

    if (!isRelease || isLocalHost) {
      // Local development web session: target local FastAPI backend
      return 'http://localhost:8000';
    }

    if (origin.isNotEmpty && !origin.startsWith('file://')) {
      return origin;
    }
    return 'https://icare-app.onrender.com';
  }

  // Non-web platforms (Android, iOS, Desktop)
  if (!isRelease) {
    // Debug / local testing mode
    if (platform == TargetPlatform.android) {
      // Android emulator loopback alias to host machine
      return 'http://10.0.2.2:8000';
    }
    return 'http://localhost:8000';
  }

  // Authoritative production release cloud backend
  return 'https://icare-app.onrender.com';
}

class ApiClient {
  late final Dio _dio;
  String? _authToken;
  String? _csrfToken;
  final bool _isWeb;
  final ConnectivityService? _connectivityService;
  final OfflineDatabaseService? _offlineDb;

  String get baseUrl => _dio.options.baseUrl;
  String? get csrfToken => _csrfToken;

  static bool _isAuthEndpoint(String path) => path.startsWith('/api/v1/auth/');

  ApiClient({
    String? baseUrl,
    ConnectivityService? connectivityService,
    OfflineDatabaseService? offlineDb,
    HttpClientAdapter? adapter,
    bool? isWebOverride,
  })  : _connectivityService = connectivityService,
        _offlineDb = offlineDb,
        _isWeb = isWebOverride ?? kIsWeb {
    final effectiveUrl = resolveDefaultApiUrl(baseUrl: baseUrl);
    _dio = Dio(BaseOptions(
      baseUrl: effectiveUrl,
      connectTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 75),
      headers: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
    ));

    if (adapter != null) {
      _dio.httpClientAdapter = adapter;
    } else {
      configurePlatformHttpAdapter(_dio);
    }

    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) async {
        if (_authToken != null && _authToken!.isNotEmpty) {
          options.headers['Authorization'] = 'Bearer $_authToken';
        }

        final isAuthPath = _isAuthEndpoint(options.path);
        if (_isWeb) {
          if (isAuthPath) {
            options.headers['X-Auth-Mode'] = 'cookie';
          }
          if (const {'POST', 'PUT', 'PATCH', 'DELETE'}.contains(options.method.toUpperCase())) {
            final csrf = (_csrfToken != null && _csrfToken!.isNotEmpty) ? _csrfToken : readWebCsrfCookie();
            if (csrf != null && csrf.isNotEmpty) {
              options.headers['X-CSRF-Token'] = csrf;
            }
          }
        }

        final bypassCache = options.extra['bypass_offline_cache'] == true || isAuthPath;

        // If offline and request is GET, instantly serve cached response if present
        if (!bypassCache &&
            options.method.toUpperCase() == 'GET' &&
            _connectivityService?.isOnline == false) {
          final cacheKey = _getCacheKey(options.path, options.queryParameters);
          final cached = await _offlineDb?.getCachedApiResponse(cacheKey);
          if (cached != null) {
            return handler.resolve(Response(
              requestOptions: options,
              data: cached,
              statusCode: 200,
              statusMessage: 'OK (Offline Cache)',
            ));
          }
        }

        return handler.next(options);
      },
      onResponse: (response, handler) async {
        // Any successful response confirms network connectivity
        _connectivityService?.reportOnline();

        final bypassCache = response.requestOptions.extra['bypass_offline_cache'] == true ||
            _isAuthEndpoint(response.requestOptions.path);

        // Transparently cache successful GET responses (never auth endpoints)
        if (!bypassCache &&
            response.requestOptions.method.toUpperCase() == 'GET' &&
            response.statusCode != null &&
            response.statusCode! >= 200 &&
            response.statusCode! < 300 &&
            response.data != null) {
          final cacheKey = _getCacheKey(
            response.requestOptions.path,
            response.requestOptions.queryParameters,
          );
          _offlineDb?.cacheApiResponse(cacheKey, response.data);
        }

        return handler.next(response);
      },
      onError: (err, handler) async {
        final isPhysOffline = _isPhysicalDisconnect(err);
        if (isPhysOffline) {
          // Immediately notify connectivity service of true physical offline state
          _connectivityService?.reportOffline();
        }

        final bypassCache = err.requestOptions.extra['bypass_offline_cache'] == true ||
            _isAuthEndpoint(err.requestOptions.path);

        // If this was a GET request and network dropped or timed out, resolve with cached data
        if (!bypassCache &&
            _isConnectionError(err) &&
            err.requestOptions.method.toUpperCase() == 'GET') {
          final cacheKey = _getCacheKey(
            err.requestOptions.path,
            err.requestOptions.queryParameters,
          );
          final cached = await _offlineDb?.getCachedApiResponse(cacheKey);
          if (cached != null) {
            return handler.resolve(Response(
              requestOptions: err.requestOptions,
              data: cached,
              statusCode: 200,
              statusMessage: 'OK (Offline Cache Fallback)',
            ));
          }
        }

        // For non-GET requests or cache misses, propagate the error
        return handler.next(err);
      },
    ));
  }

  static bool _hasNetworkErrorMessage(DioException err) {
    final msg = (err.message ?? '').toLowerCase();
    final errStr = err.error?.toString().toLowerCase() ?? '';
    const tokens = [
      'xmlhttprequest',
      'connection errored',
      'failed to fetch',
      'socketexception',
      'failed host lookup',
      'network is unreachable',
      'connection refused',
    ];
    return tokens.any((t) => msg.contains(t) || errStr.contains(t));
  }

  static bool _isPhysicalDisconnect(DioException err) {
    if (err.type == DioExceptionType.connectionError ||
        err.type == DioExceptionType.connectionTimeout ||
        err.type == DioExceptionType.sendTimeout) {
      return true;
    }
    return _hasNetworkErrorMessage(err);
  }

  static bool _isConnectionError(DioException err) {
    if (_isPhysicalDisconnect(err) || err.type == DioExceptionType.receiveTimeout) {
      return true;
    }
    if (err.response?.statusCode != null && err.response!.statusCode! >= 502) {
      return true;
    }
    return false;
  }

  static String _getCacheKey(String path, [Map<String, dynamic>? queryParameters]) {
    final uri = Uri.parse(path);
    final allParams = <String, String>{};
    uri.queryParameters.forEach((k, v) => allParams[k] = v);
    if (queryParameters != null) {
      queryParameters.forEach((k, v) => allParams[k] = v?.toString() ?? '');
    }
    if (allParams.isEmpty) {
      return uri.path;
    }
    final sortedKeys = allParams.keys.toList()..sort();
    final qs = sortedKeys.map((k) => '$k=${allParams[k]}').join('&');
    return '${uri.path}?$qs';
  }

  void setAuthToken(String? token) {
    _authToken = (token != null && token.trim().isNotEmpty) ? token.trim() : null;
  }

  void setCsrfToken(String? token) {
    _csrfToken = (token != null && token.trim().isNotEmpty) ? token.trim() : null;
  }

  /// Queries backend to recover authoritative status of an in-flight or interrupted transaction.
  /// Prevents duplicate financial transactions after network dropouts.
  Future<Map<String, dynamic>?> checkTransactionStatus(String idempotencyKey) async {
    if (idempotencyKey.isEmpty) return null;
    try {
      final res = await _dio.get(
        '/api/v1/transactions/status/$idempotencyKey',
        options: Options(
          sendTimeout: const Duration(seconds: 4),
          receiveTimeout: const Duration(seconds: 4),
        ),
      );
      if (res.statusCode == 200 && res.data is Map<String, dynamic>) {
        return res.data as Map<String, dynamic>;
      }
      return null;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        // Backend has no record of this transaction key
        return {'status': 'NotFound', 'response_code': 404};
      }
      rethrow;
    }
  }

  /// Evaluates whether an error represents a permanent validation or business rule failure
  /// that must never be retried or queued for offline retry.
  static bool isPermanentError(dynamic error) {
    if (error is DioException && error.response != null) {
      final code = error.response!.statusCode;
      return code == 400 || code == 401 || code == 403 || code == 422;
    }
    return false;
  }

  /// Returns true when a Dio error indicates no local DNS / network interface route.
  static bool isLikelyDeviceOffline(DioException err) {
    final combined = '${err.message ?? ''} ${err.error ?? ''}'.toLowerCase();
    const offlineTokens = [
      'failed host lookup',
      'network is unreachable',
      'no address associated',
      'err_internet_disconnected',
    ];
    return offlineTokens.any(combined.contains);
  }

  /// Evaluates whether a Dio error is likely caused by a sleeping backend cold start
  /// or transient socket/gateway reset and is safe to retry for idempotent auth endpoints.
  static bool isTransientColdStartError(DioException err) {
    if (err.type == DioExceptionType.cancel ||
        err.type == DioExceptionType.badCertificate ||
        isPermanentError(err)) {
      return false;
    }
    final statusCode = err.response?.statusCode;
    if (statusCode == 404 || statusCode == 429) {
      return false;
    }
    if (statusCode == 502 || statusCode == 503 || statusCode == 504) {
      return true;
    }
    return err.type == DioExceptionType.connectionTimeout ||
        err.type == DioExceptionType.receiveTimeout ||
        err.type == DioExceptionType.sendTimeout ||
        err.type == DioExceptionType.connectionError ||
        err.type == DioExceptionType.unknown;
  }

  /// Executes a POST request with bounded retry exclusively for authentication endpoints
  /// encountering Render cold-start wake-up delays, transient 502/503/504 errors, or resets.
  /// Never call this for non-idempotent financial mutation endpoints.
  Future<Response> postWithColdStartRetry(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    int maxRetries = 2,
    Duration Function(int attempt)? retryDelayBuilder,
    void Function(int nextAttempt, int totalAttempts, String statusMessage)? onRetry,
  }) async {
    int effectiveMaxAttempts = 1 + (maxRetries < 0 ? 0 : maxRetries);
    for (int attempt = 1; attempt <= effectiveMaxAttempts; attempt++) {
      try {
        return await _dio.post(
          path,
          data: data,
          queryParameters: queryParameters,
          options: options,
          cancelToken: cancelToken,
        );
      } on DioException catch (e) {
        if (!isTransientColdStartError(e) || cancelToken?.isCancelled == true) {
          rethrow;
        }
        final offline = isLikelyDeviceOffline(e);
        if (offline && effectiveMaxAttempts > 2) {
          effectiveMaxAttempts = 2;
        }
        if (attempt >= effectiveMaxAttempts) {
          rethrow;
        }
        final nextAttempt = attempt + 1;
        final statusMsg = nextAttempt == 2
            ? 'Waking banking server... Retrying sign-in ($nextAttempt/$effectiveMaxAttempts)'
            : 'Server is starting up... Finalizing connection ($nextAttempt/$effectiveMaxAttempts)';
        onRetry?.call(nextAttempt, effectiveMaxAttempts, statusMsg);
        final delay = retryDelayBuilder != null
            ? retryDelayBuilder(attempt)
            : (offline
                ? const Duration(milliseconds: 1500)
                : Duration(milliseconds: attempt == 1 ? 2500 : 5000));
        if (delay > Duration.zero) {
          await Future.delayed(delay);
        }
        if (cancelToken?.isCancelled == true) {
          rethrow;
        }
      }
    }
    throw StateError('Unreachable retry termination for $path');
  }

  /// Sends a silent non-blocking health probe to wake the backend from idle standby.
  Future<bool> warmUpServer({CancelToken? cancelToken}) async {
    try {
      final res = await _dio.get(
        '/api/health',
        cancelToken: cancelToken,
        options: Options(
          receiveTimeout: const Duration(seconds: 45),
          extra: {'bypass_offline_cache': true},
        ),
      );
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<Response> get(String path, {Map<String, dynamic>? queryParameters, Options? options, CancelToken? cancelToken}) async {
    return _dio.get(path, queryParameters: queryParameters, options: options, cancelToken: cancelToken);
  }

  Future<Response> post(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options, CancelToken? cancelToken}) async {
    return _dio.post(path, data: data, queryParameters: queryParameters, options: options, cancelToken: cancelToken);
  }

  Future<Response> put(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options, CancelToken? cancelToken}) async {
    return _dio.put(path, data: data, queryParameters: queryParameters, options: options, cancelToken: cancelToken);
  }

  Future<Response> patch(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options, CancelToken? cancelToken}) async {
    return _dio.patch(path, data: data, queryParameters: queryParameters, options: options, cancelToken: cancelToken);
  }

  Future<Response> delete(String path, {dynamic data, Map<String, dynamic>? queryParameters, Options? options, CancelToken? cancelToken}) async {
    return _dio.delete(path, data: data, queryParameters: queryParameters, options: options, cancelToken: cancelToken);
  }
}
