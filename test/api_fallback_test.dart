import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qvatube_apk/core/config/app_config.dart';
import 'package:qvatube_apk/core/network/api_client.dart';
import 'package:qvatube_apk/core/network/response_cache.dart';
import 'package:qvatube_apk/core/storage/app_preferences.dart';
import 'package:qvatube_apk/features/catalog/domain/catalog_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MultiHostAdapter implements HttpClientAdapter {
  _MultiHostAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<String> requestedUris = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requestedUris.add(options.uri.toString());
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(Map<String, dynamic> body, [int status = 200]) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  setUp(() {
    AppConfig.resetToPrimary();
    OfflineStatus.markOnline();
  });

  tearDown(() {
    AppConfig.resetToPrimary();
    OfflineStatus.markOnline();
  });

  test('cambia automáticamente al endpoint de respaldo si .live falla por red',
      () async {
    final adapter = _MultiHostAdapter((options) async {
      if (options.uri.host == 'qvatube.live') {
        throw DioException.connectionError(
          requestOptions: options,
          reason: 'Failed host lookup',
          error: const SocketException('Failed host lookup'),
        );
      }
      return _jsonResponse({'ok': true, 'host': options.uri.host});
    });

    final dio = Dio(BaseOptions(baseUrl: AppConfig.apiBaseUrl))
      ..httpClientAdapter = adapter;
    final client = ApiClient(
      dio: dio,
      fallbackBaseUrl: AppConfig.apiFallbackBaseUrl,
    );

    final first = await client.get('/api/movies');
    expect((first.data as Map)['host'], 'qvatube.coalbyte.fun');
    expect(AppConfig.isUsingFallback, isTrue);
    expect(
      absoluteMediaUrl('/cover/1/2'),
      'http://qvatube.coalbyte.fun:27253/cover/1/2',
    );
    expect(adapter.requestedUris, [
      'https://qvatube.live/api/movies',
      'http://qvatube.coalbyte.fun:27253/api/movies',
    ]);

    // La siguiente petición ya va directo al respaldo sin reintentar .live.
    final second = await client.get('/api/series');
    expect((second.data as Map)['ok'], isTrue);
    expect(
      adapter.requestedUris.last,
      'http://qvatube.coalbyte.fun:27253/api/series',
    );
    expect(adapter.requestedUris.length, 3);
  });

  test('cambia al respaldo ante un error 522 de Cloudflare en .live', () async {
    final adapter = _MultiHostAdapter((options) async {
      if (options.uri.host == 'qvatube.live') {
        return _jsonResponse({'error': 'Origin timed out'}, 522);
      }
      return _jsonResponse({'ok': true});
    });

    final dio = Dio(BaseOptions(baseUrl: AppConfig.apiBaseUrl))
      ..httpClientAdapter = adapter;
    final client = ApiClient(
      dio: dio,
      fallbackBaseUrl: AppConfig.apiFallbackBaseUrl,
    );

    final response = await client.get('/api/movies');
    expect((response.data as Map)['ok'], isTrue);
    expect(AppConfig.isUsingFallback, isTrue);
  });

  test('un 401 en .live no dispara el cambio al respaldo', () async {
    final adapter = _MultiHostAdapter((options) async {
      return _jsonResponse({'error': 'No autenticado'}, 401);
    });

    final dio = Dio(BaseOptions(baseUrl: AppConfig.apiBaseUrl))
      ..httpClientAdapter = adapter;
    final client = ApiClient(
      dio: dio,
      fallbackBaseUrl: AppConfig.apiFallbackBaseUrl,
    );

    await expectLater(
      client.get('/api/auth/me'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 401)),
    );
    expect(AppConfig.isUsingFallback, isFalse);
    expect(adapter.requestedUris.length, 1);
  });

  test('si ambos endpoints fallan por red, no deja fijado el respaldo',
      () async {
    final adapter = _MultiHostAdapter((options) async {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'Network is unreachable',
        error: const SocketException('Network is unreachable'),
      );
    });

    final dio = Dio(BaseOptions(baseUrl: AppConfig.apiBaseUrl))
      ..httpClientAdapter = adapter;
    final client = ApiClient(
      dio: dio,
      fallbackBaseUrl: AppConfig.apiFallbackBaseUrl,
    );

    await expectLater(
      client.get('/api/movies'),
      throwsA(isA<ApiException>().having((e) => e.network, 'network', isTrue)),
    );
    expect(AppConfig.isUsingFallback, isFalse);
    expect(client.dio.options.baseUrl, AppConfig.apiBaseUrl);
  });

  test('la cookie de sesión se conserva entre qvatube.live y el respaldo',
      () async {
    SharedPreferences.setMockInitialValues({
      AppConfig.sessionCookieKey: 'token-123',
      AppConfig.sessionHostKey: 'qvatube.live',
    });
    final prefs = await SharedPreferences.getInstance();
    final store = SessionStore(prefs);

    AppConfig.activateFallback();
    expect(SessionStore.currentHost, 'qvatube.coalbyte.fun');
    expect(store.cookie, 'token-123');
  });
}
