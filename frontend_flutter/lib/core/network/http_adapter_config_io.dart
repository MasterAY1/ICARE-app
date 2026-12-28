import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';

void configurePlatformHttpAdapter(Dio dio) {
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 30)
        ..idleTimeout = const Duration(seconds: 8)
        ..autoUncompress = true
        ..maxConnectionsPerHost = 6;
      return client;
    },
  );
}

String? readWebCsrfCookie() => null;
