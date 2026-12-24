import 'package:dio/dio.dart';

import '../config/app_config.dart';
import 'response_cache.dart';

/// Error de negocio devuelto por la API.
class ApiException implements Exception {
  const ApiException(
    this.message, {
    this.statusCode,
    this.details,
    this.network = false,
  });

  final String message;
  final int? statusCode;
  final Map<String, dynamic>? details;

  /// `true` si falló por falta de red (sin respuesta del servidor).
  final bool network;

  @override
  String toString() => message;
}

/// Las llamadas remotas están desactivadas mientras no se define el
/// contenido de cada pantalla.
class RemoteCallsDisabledException extends ApiException {
  const RemoteCallsDisabledException([this.operation = 'la operación'])
    : super('Las llamadas al servidor están deshabilitadas para $operation.');

  final String operation;
}

/// Cliente HTTP de QvaTube.
///
/// - Base URL desde `AppConfig.apiBaseUrl`, con cambio automático a
///   `AppConfig.apiFallbackBaseUrl` si el dominio principal falla.
/// - Envía la cookie de sesión `qva_session` y la captura del `Set-Cookie`
///   (la API de autenticación usa cookie HttpOnly, ver `securitySchemes` en
///   doc/openapi.json).
class ApiClient {
  ApiClient({
    Dio? dio,
    String baseUrl = AppConfig.apiBaseUrl,
    String? fallbackBaseUrl,
    this.remoteCallsEnabled = AppConfig.remoteCallsEnabled,
    String sessionCookieName = 'qva_session',
    void Function(String? cookie)? onSessionCookie,
    this.responseCache,
  }) : _syncGlobalConfig =
           (dio == null && baseUrl == AppConfig.apiBaseUrl) ||
           fallbackBaseUrl != null,
       _primaryBaseUrl = dio != null && dio.options.baseUrl.isNotEmpty
           ? dio.options.baseUrl
           : baseUrl,
       _fallbackBaseUrl =
           fallbackBaseUrl ??
           (dio == null && baseUrl == AppConfig.apiBaseUrl
               ? AppConfig.apiFallbackBaseUrl
               : null) {
    final initialBaseUrl = _syncGlobalConfig && dio == null
        ? AppConfig.activeApiBaseUrl
        : baseUrl;
    _dio =
        dio ??
        Dio(
          BaseOptions(
            baseUrl: initialBaseUrl,
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 30),
            sendTimeout: const Duration(seconds: 30),
            contentType: Headers.jsonContentType,
            responseType: ResponseType.json,
            // La API no usa CORS en el móvil, pero accept cookies igualmente.
            headers: const {'Accept': 'application/json'},
          ),
        );
    _cookieInterceptor = SessionCookieInterceptor(
      name: sessionCookieName,
      onCookie: (cookie) => onSessionCookie?.call(cookie),
    );
    _dio.interceptors.add(_cookieInterceptor);
    // Sin red ya detectada: no esperar 15 s por cada petición antes de usar
    // la copia guardada.
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (OfflineStatus.offline.value) {
            options.connectTimeout = const Duration(seconds: 5);
          }
          handler.next(options);
        },
      ),
    );
  }

  /// Copia en disco de las respuestas para usar la app sin conexión.
  final ResponseCache? responseCache;

  late final Dio _dio;
  final bool _syncGlobalConfig;
  final String _primaryBaseUrl;
  final String? _fallbackBaseUrl;
  bool _fallbackActivated = false;

  /// Si es `false` ninguna petición sale del dispositivo.
  final bool remoteCallsEnabled;
  late final SessionCookieInterceptor _cookieInterceptor;

  Dio get dio => _dio;

  /// Cookie de sesión actual (`qva_session`).
  String? get sessionCookie => _cookieInterceptor.cookie;

  set sessionCookie(String? value) {
    _cookieInterceptor.cookie = value;
    _cookieInterceptor.onCookie?.call(value);
  }

  /// `GET` con respaldo sin conexión: si la red falla y hay una copia
  /// guardada de esta misma consulta, se devuelve esa copia (con
  /// `extra['fromCache'] = true`).
  Future<Response<dynamic>> get(
    String path, {
    Map<String, dynamic>? query,
    CancelToken? cancelToken,
    String operation = 'la consulta',
    bool requireHttps = false,
  }) async {
    final cache = responseCache;
    final key = cache != null && ResponseCache.isCacheable(path)
        ? ResponseCache.keyFor(path, query, sessionCookie)
        : null;
    try {
      final response = await _send(
        () => _dio.get<dynamic>(
          requireHttps ? _httpsUrl(path) : path,
          queryParameters: query,
          cancelToken: cancelToken,
          options: requireHttps ? Options(followRedirects: false) : null,
        ),
        operation: operation,
        requireHttps: requireHttps,
      );
      OfflineStatus.markOnline();
      if (key != null && response.statusCode == 200) {
        // Sin await: guardar no retrasa la pantalla.
        cache!.store(key, response.data);
      }
      return response;
    } on ApiException catch (error) {
      if (!error.network) rethrow;
      OfflineStatus.markOffline();
      final cached = key == null ? null : await cache!.read(key);
      if (cached == null) rethrow;
      return Response<dynamic>(
        requestOptions: RequestOptions(path: path, queryParameters: query),
        data: cached,
        statusCode: 200,
        extra: const {'fromCache': true},
      );
    }
  }

  Future<Response<dynamic>> post(
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    CancelToken? cancelToken,
    String operation = 'la operación',
    bool requireHttps = false,
  }) {
    return _send(
      () => _dio.post<dynamic>(
        requireHttps ? _httpsUrl(path) : path,
        data: body,
        queryParameters: query,
        cancelToken: cancelToken,
        options: requireHttps ? Options(followRedirects: false) : null,
      ),
      operation: operation,
      requireHttps: requireHttps,
    );
  }

  Future<Response<dynamic>> delete(
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    CancelToken? cancelToken,
    String operation = 'la operación',
  }) {
    return _send(
      () => _dio.delete<dynamic>(
        path,
        data: body,
        queryParameters: query,
        cancelToken: cancelToken,
      ),
      operation: operation,
    );
  }

  Future<Response<dynamic>> postForm(
    String path, {
    required FormData formData,
    Map<String, dynamic>? query,
    CancelToken? cancelToken,
    String operation = 'la operación',
    bool requireHttps = false,
  }) {
    var attempt = 0;
    return _send(
      () {
        final payload = attempt++ == 0 ? formData : formData.clone();
        return _dio.post<dynamic>(
          requireHttps ? _httpsUrl(path) : path,
          data: payload,
          queryParameters: query,
          cancelToken: cancelToken,
          options: requireHttps ? Options(followRedirects: false) : null,
        );
      },
      operation: operation,
      requireHttps: requireHttps,
    );
  }

  String _httpsUrl(String path) {
    final uri = Uri.parse(_primaryBaseUrl).resolve(path);
    if (uri.scheme != 'https') {
      throw const ApiException('Esta operación requiere una conexión HTTPS.');
    }
    return uri.toString();
  }

  Future<Response<dynamic>> _send(
    Future<Response<dynamic>> Function() request, {
    String operation = 'la operación',
    bool requireHttps = false,
  }) async {
    if (!remoteCallsEnabled) {
      throw RemoteCallsDisabledException(operation);
    }
    if (!requireHttps &&
        _syncGlobalConfig &&
        _dio.options.baseUrl != AppConfig.activeApiBaseUrl) {
      _dio.options.baseUrl = AppConfig.activeApiBaseUrl;
    }
    try {
      return await request();
    } on DioException catch (error) {
      if (!requireHttps && _shouldTryFallback(error)) {
        final fallback = _fallbackBaseUrl!;
        _dio.options.baseUrl = fallback;
        try {
          final response = await request();
          _fallbackActivated = true;
          if (_syncGlobalConfig) {
            AppConfig.activateFallback(fallback);
          }
          return response;
        } on DioException catch (fallbackError) {
          if (fallbackError.response != null) {
            // El servidor de respaldo respondió (p. ej. 401/404): está vivo,
            // así que mantenemos el respaldo activo.
            _fallbackActivated = true;
            if (_syncGlobalConfig) {
              AppConfig.activateFallback(fallback);
            }
            throw _toApiException(fallbackError);
          }
          // El respaldo también falló por red (sin conexión): restauramos el
          // principal si ningún otro hilo activó el respaldo.
          if (!_fallbackActivated) {
            _dio.options.baseUrl = _primaryBaseUrl;
          }
          throw _toApiException(fallbackError);
        }
      }
      throw _toApiException(error);
    }
  }

  bool _shouldTryFallback(DioException error) {
    final fallback = _fallbackBaseUrl;
    if (fallback == null || fallback.isEmpty) return false;
    final attempted = _trimTrailingSlash(error.requestOptions.baseUrl);
    final normalizedFallback = _trimTrailingSlash(fallback);
    if (attempted == normalizedFallback) return false;

    if (error.type == DioExceptionType.cancel) return false;

    final status = error.response?.statusCode;
    if (status != null) {
      // Errores de gateway/proxy o Cloudflare (502, 503, 504, 520-530).
      return status == 502 ||
          status == 503 ||
          status == 504 ||
          (status >= 520 && status <= 530);
    }

    return error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout ||
        error.type == DioExceptionType.badCertificate ||
        error.type == DioExceptionType.unknown;
  }

  static String _trimTrailingSlash(String url) =>
      url.endsWith('/') ? url.substring(0, url.length - 1) : url;

  ApiException _toApiException(DioException error) {
    return ApiException(
      _describe(error),
      statusCode: error.response?.statusCode,
      details: error.response?.data is Map
          ? Map<String, dynamic>.from(error.response!.data as Map)
          : null,
      network:
          error.response == null &&
          error.type != DioExceptionType.cancel &&
          error.type != DioExceptionType.badCertificate,
    );
  }

  String _describe(DioException error) {
    final status = error.response?.statusCode;
    final data = error.response?.data;
    if (data is Map && data['error'] is String) {
      return data['error'] as String;
    }
    if (data is Map && data['message'] is String) {
      return data['message'] as String;
    }
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout =>
        'La conexión tardó demasiado. Inténtalo de nuevo.',
      DioExceptionType.connectionError =>
        'Sin conexión con el servidor de QvaTube.',
      DioExceptionType.badCertificate => 'Certificado del servidor no válido.',
      _ =>
        status == null
            ? 'No se pudo completar la operación.'
            : 'Error $status: ${error.message ?? 'operación fallida'}',
    };
  }
}

/// Captura la cookie de sesión `qva_session` y la reenvía en cada petición.
class SessionCookieInterceptor extends Interceptor {
  SessionCookieInterceptor({this.onCookie, this.name = 'qva_session'});

  final String name;

  /// Se invoca cada vez que el servidor renueva la cookie de sesión.
  final void Function(String? cookie)? onCookie;

  String? cookie;

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    final setCookie = response.headers['set-cookie'];
    if (setCookie != null && setCookie.isNotEmpty) {
      for (final raw in setCookie) {
        final pair = raw.split(';').first;
        final separator = pair.indexOf('=');
        if (separator > 0 && pair.substring(0, separator).trim() == name) {
          final value = pair.substring(separator + 1).trim();
          if (value.isNotEmpty) {
            cookie = value;
            onCookie?.call(value);
          }
        }
      }
    }
    handler.next(response);
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final current = cookie;
    if (current != null && current.isNotEmpty) {
      options.headers['cookie'] = '$name=$current';
    }
    handler.next(options);
  }
}
