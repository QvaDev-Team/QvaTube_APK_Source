import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Posición de reproducción guardada en el propio dispositivo.
///
/// Complementa al progreso del servidor (`/api/progress`):
///  - funciona sin conexión (archivos descargados, red caída);
///  - cubre archivos que no son del catálogo (recibidos por Wi-Fi o
///    descargados de Telegram sin ficha), que el servidor no conoce;
///  - se guarda cada pocos segundos y al salir de la app, así que la
///    posición no se pierde aunque el sistema cierre la app.
class PlaybackProgressStore {
  PlaybackProgressStore._();

  static const String _prefsKey = 'qvatube.playback_progress';

  /// Máximo de entradas: se descartan las más antiguas.
  static const int maxEntries = 300;

  /// Por debajo de esto no vale la pena reanudar.
  static const double minResumeSeconds = 5;

  /// A menos de esto del final se considera terminado (empieza de cero).
  static const double endMarginSeconds = 15;

  static SharedPreferences? _prefs;
  static Map<String, Map<String, dynamic>>? _cache;

  /// Para pruebas: reinicia la caché en memoria.
  static void resetForTest() {
    _prefs = null;
    _cache = null;
  }

  /// Clave del archivo: la del catálogo si la tiene y, si no, su ruta local.
  static String? keyFor({
    required int chatId,
    required int msgId,
    String? localPath,
  }) {
    if (chatId != 0) return 'c:$chatId:$msgId';
    if (localPath != null && localPath.isNotEmpty) return 'f:$localPath';
    if (msgId != 0) return 'm:$msgId';
    return null;
  }

  static Future<Map<String, Map<String, dynamic>>> _load() async {
    final cached = _cache;
    if (cached != null) return cached;
    final prefs = _prefs ??= await SharedPreferences.getInstance();
    final map = <String, Map<String, dynamic>>{};
    final raw = prefs.getString(_prefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final data = jsonDecode(raw);
        if (data is Map) {
          data.forEach((k, v) {
            if (k is String && v is Map) {
              map[k] = Map<String, dynamic>.from(v);
            }
          });
        }
      } catch (_) {}
    }
    return _cache = map;
  }

  static Future<void> _persist() async {
    final map = _cache;
    final prefs = _prefs;
    if (map == null || prefs == null) return;
    if (map.length > maxEntries) {
      final keys = map.keys.toList()
        ..sort(
          (a, b) => ((map[a]?['t'] as num?) ?? 0).compareTo(
            (map[b]?['t'] as num?) ?? 0,
          ),
        );
      for (final k in keys.take(map.length - maxEntries)) {
        map.remove(k);
      }
    }
    await prefs.setString(_prefsKey, jsonEncode(map));
  }

  /// Posición guardada (segundos) o `null` si no hay nada que reanudar.
  static Future<double?> read(String? key) async {
    if (key == null) return null;
    final entry = (await _load())[key];
    final pos = (entry?['p'] as num?)?.toDouble();
    if (pos == null || pos < minResumeSeconds) return null;
    return pos;
  }

  /// Guarda la posición. Si está casi al final, borra la entrada para que
  /// la próxima vez empiece desde el principio.
  static Future<void> save(
    String? key, {
    required double positionSeconds,
    double? durationSeconds,
  }) async {
    if (key == null) return;
    final map = await _load();
    final dur = durationSeconds ?? 0;
    final finished = dur > 0 && positionSeconds >= dur - endMarginSeconds;
    if (finished || positionSeconds < minResumeSeconds) {
      if (finished && map.remove(key) != null) await _persist();
      return;
    }
    map[key] = {
      'p': double.parse(positionSeconds.toStringAsFixed(1)),
      if (dur > 0) 'd': double.parse(dur.toStringAsFixed(1)),
      't': DateTime.now().millisecondsSinceEpoch,
    };
    await _persist();
  }

  /// Borra la posición guardada de un archivo.
  static Future<void> clear(String? key) async {
    if (key == null) return;
    final map = await _load();
    if (map.remove(key) != null) await _persist();
  }
}
