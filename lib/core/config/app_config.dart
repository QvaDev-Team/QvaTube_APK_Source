/// Configuración global de la app.
abstract final class AppConfig {
  const AppConfig._();

  /// Base URL de la API de QvaTube (doc/openapi.json -> servers[0].url).
  ///
  /// Puede sobreescribirse en build con:
  /// `flutter run --dart-define=API_URL=https://host/`
  ///
  /// Producción: `https://qvatube.live/` (Cloudflare, sin puerto).
  static const String apiBaseUrl = String.fromEnvironment(
    'API_URL',
    defaultValue: 'https://qvatube.live/',
  );

  /// Endpoint de respaldo cuando el dominio principal (`qvatube.live`) falla.
  ///
  /// Puede sobreescribirse en build con:
  /// `flutter run --dart-define=API_FALLBACK_URL=http://host:puerto/`
  /// o desactivarse pasando `--dart-define=API_FALLBACK_URL=`.
  static const String apiFallbackBaseUrl = String.fromEnvironment(
    'API_FALLBACK_URL',
    defaultValue: 'http://qvatube.coalbyte.fun:27253/',
  );

  static String _activeApiBaseUrl = apiBaseUrl;

  /// Base URL activa en tiempo de ejecución. Empieza en [apiBaseUrl] y cambia
  /// automáticamente a [apiFallbackBaseUrl] si el servidor principal falla.
  static String get activeApiBaseUrl => _activeApiBaseUrl;

  /// `true` si hay un endpoint de respaldo distinto al principal.
  static bool get hasFallbackEndpoint =>
      apiFallbackBaseUrl.isNotEmpty &&
      _trimTrailingSlash(apiFallbackBaseUrl) != _trimTrailingSlash(apiBaseUrl);

  /// `true` si la app cambió al endpoint de respaldo.
  static bool get isUsingFallback =>
      hasFallbackEndpoint &&
      _trimTrailingSlash(_activeApiBaseUrl) ==
          _trimTrailingSlash(apiFallbackBaseUrl);

  /// Activa el endpoint de respaldo para futuras peticiones y URLs de medios.
  static void activateFallback([String? customFallback]) {
    final target = customFallback ?? apiFallbackBaseUrl;
    if (target.isEmpty) return;
    _activeApiBaseUrl = target.endsWith('/') ? target : '$target/';
  }

  /// Vuelve al endpoint principal (`apiBaseUrl`).
  static void resetToPrimary() {
    _activeApiBaseUrl = apiBaseUrl;
  }

  /// Hosts equivalentes que apuntan al mismo servidor de QvaTube (principal +
  /// respaldo). Cambiar entre ellos no invalida la cookie `qva_session`.
  static Set<String> get knownApiHosts {
    final hosts = <String>{};
    for (final raw in [apiBaseUrl, apiFallbackBaseUrl, _activeApiBaseUrl]) {
      final host = Uri.tryParse(raw)?.host;
      if (host != null && host.isNotEmpty) {
        hosts.add(host);
      }
    }
    return hosts;
  }

  static String _trimTrailingSlash(String url) =>
      url.endsWith('/') ? url.substring(0, url.length - 1) : url;

  /// Web pública (la raíz `/` es solo una landing publicitaria).
  static String get webUrl {
    final base = _trimTrailingSlash(activeApiBaseUrl);
    return '$base/web';
  }

  /// Las pantallas ya están conectadas a la API de QvaTube. Si hay que dejar
  /// la app en modo "sin red" (por ejemplo, mientras se define el contenido
  /// de alguna pantalla), basta con poner este flag en `false`: el cliente
  /// lanza `RemoteCallsDisabledException` y la UI avisa al usuario.
  static const bool remoteCallsEnabled = true;

  /// Clave de almacenamiento para saber si ya se mostró la pantalla de
  /// introducción (intro) en este dispositivo.
  static const String introSeenKey = 'qvatube.intro_seen';

  /// Clave de almacenamiento de la sesión (cookie `qva_session`).
  static const String sessionCookieKey = 'qvatube.session_cookie';

  /// Host al que pertenece la cookie guardada. Las cookies van ligadas al
  /// dominio: si la API cambia de host (p. ej. hidenplay.net -> qvatube.live)
  /// la sesión guardada se descarta y hay que iniciar sesión de nuevo.
  static const String sessionHostKey = 'qvatube.session_host';

  /// Último usuario de `GET /api/auth/me` (JSON), para entrar sin red.
  static const String sessionUserKey = 'qvatube.session_user';

  /// Manifiesto JSON con la última versión publicada.
  ///
  /// Lo publica el workflow de GitHub Actions (archivo `latest.json` de la
  /// release). Formato:
  /// `{"version_code": 2002, "version_name": "1.0.2", "url": "https://.../qvatube.apk"}`
  ///
  /// Se puede cambiar en build con
  /// `--dart-define=UPDATE_MANIFEST_URL=https://tu-servidor/latest.json`.
  static const String updateManifestUrl = String.fromEnvironment(
    'UPDATE_MANIFEST_URL',
    defaultValue: 'https://github.com/QvaDev-Team/QvaTube_APK/releases/download/latest/latest.json',
  );

  /// URL directa del APK de la última versión.
  ///
  /// Se usa como plan B: si no hay manifiesto, la app descarga este APK y lee
  /// su `versionCode` para saber si hay algo nuevo.
  static const String updateApkUrl = String.fromEnvironment(
    'UPDATE_APK_URL',
    defaultValue: 'https://github.com/QvaDev-Team/QvaTube_APK/releases/download/latest/qvatube.apk',
  );

  /// API de GitHub Releases del repositorio de distribución.
  static const String updateReleasesApiUrl = String.fromEnvironment(
    'UPDATE_RELEASES_API_URL',
    defaultValue:
        'https://api.github.com/repos/QvaDev-Team/QvaTube_APK/releases',
  );

  /// Comunidad de Telegram (canal público, no el bot de subidas).
  static const String telegramCommunityUrl = 'https://t.me/qvatube';

  /// Clave de la preferencia con el tema (temporada) activo.
  static const String themeIdKey = 'qvatube.theme_id';

  /// Claves de preferencias locales de la app.
  static const String showNewBadgesKey = 'qvatube.show_new_badges';
  static const String showContinueWatchingKey =
      'qvatube.show_continue_watching';

  /// Modo de reproducción del catálogo de música (`shuffle` o `linear`).
  static const String musicPlayModeKey = 'qvatube.music_play_mode';

  /// Última versión instalada registrada en el dispositivo.
  static const String lastVersionCodeKey = 'qvatube.last_version_code';
}
