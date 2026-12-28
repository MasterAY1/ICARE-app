import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_flutter/core/network/api_client.dart';

class _TestHttpAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options, int callIndex) handler;
  int calls = 0;

  _TestHttpAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final idx = ++calls;
    return handler(options, idx);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _body(String text, int statusCode, {String contentType = Headers.jsonContentType}) {
  return ResponseBody.fromBytes(
    Uint8List.fromList(utf8.encode(text)),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [contentType],
    },
  );
}

void main() {
  group('resolveDefaultApiUrl - Production Environment Isolation', () {
    test('explicit baseUrl parameter always takes top priority', () {
      final url = resolveDefaultApiUrl(
        baseUrl: 'http://custom-proxy:9999',
        isWebOverride: true,
        isReleaseOverride: false,
      );
      expect(url, equals('http://custom-proxy:9999'));
    });

    test('web local development on localhost defaults to local backend', () {
      final url = resolveDefaultApiUrl(
        isWebOverride: true,
        isReleaseOverride: false,
        webHostOverride: 'localhost',
        webOriginOverride: 'http://localhost:3000',
      );
      expect(url, equals('http://localhost:8000'));
    });

    test('web local development on 127.0.0.1 defaults to local backend', () {
      final url = resolveDefaultApiUrl(
        isWebOverride: true,
        isReleaseOverride: false,
        webHostOverride: '127.0.0.1',
        webOriginOverride: 'http://127.0.0.1:52134',
      );
      expect(url, equals('http://localhost:8000'));
    });

    test('web debug build never silently falls back to cloud production', () {
      // Even if host is not localhost, debug mode forces localhost backend
      final url = resolveDefaultApiUrl(
        isWebOverride: true,
        isReleaseOverride: false,
        webHostOverride: 'dev-machine.local',
      );
      expect(url, equals('http://localhost:8000'));
    });

    test('web release build defaults to hosting origin', () {
      final url = resolveDefaultApiUrl(
        isWebOverride: true,
        isReleaseOverride: true,
        webHostOverride: 'icare-banking.vercel.app',
        webOriginOverride: 'https://icare-banking.vercel.app',
      );
      expect(url, equals('https://icare-banking.vercel.app'));
    });

    test('android debug build routes to host machine via emulator loopback alias', () {
      final url = resolveDefaultApiUrl(
        isWebOverride: false,
        isReleaseOverride: false,
        platformOverride: TargetPlatform.android,
      );
      expect(url, equals('http://10.0.2.2:8000'));
    });

    test('iOS debug build routes to localhost', () {
      final url = resolveDefaultApiUrl(
        isWebOverride: false,
        isReleaseOverride: false,
        platformOverride: TargetPlatform.iOS,
      );
      expect(url, equals('http://localhost:8000'));
    });

    test('desktop debug build routes to localhost', () {
      final url = resolveDefaultApiUrl(
        isWebOverride: false,
        isReleaseOverride: false,
        platformOverride: TargetPlatform.windows,
      );
      expect(url, equals('http://localhost:8000'));
    });

    test('mobile native release build targets authoritative cloud backend', () {
      final url = resolveDefaultApiUrl(
        isWebOverride: false,
        isReleaseOverride: true,
        platformOverride: TargetPlatform.android,
      );
      expect(url, equals('https://icare-app.onrender.com'));
    });
  });

  group('ApiClient Base URL Verification', () {
    test('instantiates with custom baseUrl and exposes it correctly', () {
      final client = ApiClient(baseUrl: 'http://test-server:8000');
      expect(client.baseUrl, equals('http://test-server:8000'));
    });
  });

  group('ApiClient Cold-Start Retry & Warm-Up', () {
    test('postWithColdStartRetry retries transient 502 and 503 then succeeds', () async {
      final retryMessages = <String>[];
      final adapter = _TestHttpAdapter((options, callIndex) async {
        if (callIndex == 1) {
          return _body('<html>502 Bad Gateway</html>', 502, contentType: 'text/html');
        }
        if (callIndex == 2) {
          return _body('<html>503 Service Unavailable</html>', 503, contentType: 'text/html');
        }
        return _body(jsonEncode({'ok': true}), 200);
      });

      final client = ApiClient(
        baseUrl: 'http://test-server:8000',
        adapter: adapter,
        isWebOverride: false,
      );
      final res = await client.postWithColdStartRetry(
        '/api/v1/auth/login',
        data: {'username': 'u', 'password': 'p'},
        retryDelayBuilder: (_) => Duration.zero,
        onRetry: (next, total, msg) => retryMessages.add(msg),
      );
      expect(res.statusCode, 200);
      expect(adapter.calls, 3);
      expect(retryMessages.length, 2);
      expect(retryMessages.first, contains('Waking banking server'));
    });

    test('postWithColdStartRetry retries connectionTimeout then succeeds', () async {
      final adapter = _TestHttpAdapter((options, callIndex) async {
        if (callIndex == 1) {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionTimeout,
          );
        }
        return _body(jsonEncode({'ok': true}), 200);
      });

      final client = ApiClient(
        baseUrl: 'http://test-server:8000',
        adapter: adapter,
        isWebOverride: false,
      );
      final res = await client.postWithColdStartRetry(
        '/api/v1/auth/login',
        retryDelayBuilder: (_) => Duration.zero,
      );
      expect(res.statusCode, 200);
      expect(adapter.calls, 2);
    });

    test('postWithColdStartRetry does not retry HTTP 401 or 429', () async {
      for (final status in [401, 429]) {
        final adapter = _TestHttpAdapter((options, callIndex) async {
          return _body(jsonEncode({'detail': 'Rejected'}), status);
        });
        final client = ApiClient(
          baseUrl: 'http://test-server:8000',
          adapter: adapter,
          isWebOverride: false,
        );
        await expectLater(
          client.postWithColdStartRetry(
            '/api/v1/auth/login',
            retryDelayBuilder: (_) => Duration.zero,
          ),
          throwsA(isA<DioException>()),
        );
        expect(adapter.calls, 1, reason: 'Status $status must fail immediately without retry');
      }
    });

    test('warmUpServer returns true on 200 and false cleanly on network error', () async {
      final okClient = ApiClient(
        baseUrl: 'http://test-server:8000',
        adapter: _TestHttpAdapter((options, _) async {
          expect(options.path, '/api/health');
          return _body(jsonEncode({'status': 'healthy'}), 200);
        }),
        isWebOverride: false,
      );
      expect(await okClient.warmUpServer(), isTrue);

      final failClient = ApiClient(
        baseUrl: 'http://test-server:8000',
        adapter: _TestHttpAdapter((options, _) async {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          );
        }),
        isWebOverride: false,
      );
      expect(await failClient.warmUpServer(), isFalse);
    });
  });
}
