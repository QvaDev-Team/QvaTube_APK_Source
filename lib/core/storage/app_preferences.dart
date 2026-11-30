import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';

/// Instancia de `SharedPreferences` inyectada en `main()`.
final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('sharedPreferencesProvider debe sobrescribirse');
});

/// ¿Ya se mostró la pantalla de introducción en este dispositivo?
final introSeenProvider = Provider<bool>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  return prefs.getBool(AppConfig.introSeenKey) ?? false;
});

/// Marca la intro como vista para que solo aparezca la primera vez.
Future<void> markIntroAsSeen(WidgetRef ref) async {
  final prefs = ref.read(sharedPreferencesProvider);
  await prefs.setBool(AppConfig.introSeenKey, true);
  ref.invalidate(introSeenProvider);
}

/// Guarda la cookie de sesión (`qva_session`) para que la sesión sobreviva
/// al cierre de la app.
class SessionStore {
  const SessionStore(this._prefs);

  final SharedPreferences _prefs;

  /// Host de la API actual (p. ej. `qvatube.live`).
  static String get currentHost =>
      Uri.tryParse(AppConfig.activeApiBaseUrl)?.host ??
      AppConfig.activeApiBaseUrl;

  /// Cookie guardada, solo si pertenece a un host conocido de la API
  /// (principal o respaldo).
  ///
  /// Las cookies están ligadas al dominio: una sesión guardada para otro
  /// servidor (las versiones anteriores usaban `qvatube.hidenplay.net` y no
  /// guardaban el host) no vale en el nuevo, así que se descarta junto con
  /// el usuario guardado y la app pide iniciar sesión de nuevo. Cambiar entre
  /// el dominio principal (`qvatube.live`) y el respaldo
  /// (`qvatube.coalbyte.fun`) conserva la sesión porque apuntan al mismo
  /// servidor.
  String? get cookie {
    final value = _prefs.getString(AppConfig.sessionCookieKey);
    if (value == null || value.isEmpty) return null;
    final savedHost = _prefs.getString(AppConfig.sessionHostKey);
    if (savedHost == null || !AppConfig.knownApiHosts.contains(savedHost)) {
      _prefs.remove(AppConfig.sessionCookieKey);
      _prefs.remove(AppConfig.sessionHostKey);
      _prefs.remove(AppConfig.sessionUserKey);
      return null;
    }
    return value;
  }

  Future<void> save(String? cookie) async {
    if (cookie == null || cookie.isEmpty) {
      await _prefs.remove(AppConfig.sessionCookieKey);
      await _prefs.remove(AppConfig.sessionHostKey);
      return;
    }
    await _prefs.setString(AppConfig.sessionCookieKey, cookie);
    await _prefs.setString(AppConfig.sessionHostKey, currentHost);
  }

  /// Último usuario conocido, para abrir la app con mala conexión sin
  /// volver a pedir el login.
  Map<String, dynamic>? get user {
    final raw = _prefs.getString(AppConfig.sessionUserKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final data = jsonDecode(raw);
      return data is Map ? Map<String, dynamic>.from(data) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveUser(Map<String, dynamic>? user) async {
    if (user == null) {
      await _prefs.remove(AppConfig.sessionUserKey);
      return;
    }
    await _prefs.setString(AppConfig.sessionUserKey, jsonEncode(user));
  }
}

final sessionStoreProvider = Provider<SessionStore>((ref) {
  return SessionStore(ref.watch(sharedPreferencesProvider));
});
