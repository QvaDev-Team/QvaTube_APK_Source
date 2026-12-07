import 'package:flutter/foundation.dart';
import 'package:window_manager/window_manager.dart';

import 'device_channel.dart';

/// Pantalla completa de la ventana en escritorio (Windows, Linux, macOS).
///
/// En el teléfono el reproductor usa el modo inmersivo y la orientación
/// horizontal; en escritorio eso no hace nada, así que hay que poner la
/// propia ventana a pantalla completa.
abstract final class DesktopFullscreen {
  const DesktopFullscreen._();

  static bool _ready = false;

  /// Llamar en `main()` antes de `runApp`.
  static Future<void> init() async {
    if (!DeviceChannel.isDesktop) return;
    try {
      await windowManager.ensureInitialized();
      _ready = true;
    } catch (error) {
      debugPrint('[DesktopFullscreen] No disponible: $error');
    }
  }

  static bool get available => _ready;

  static Future<bool> isFullScreen() async {
    if (!_ready) return false;
    try {
      return await windowManager.isFullScreen();
    } catch (_) {
      return false;
    }
  }

  static Future<void> set(bool value) async {
    if (!_ready) return;
    try {
      if (await windowManager.isFullScreen() == value) return;
      await windowManager.setFullScreen(value);
    } catch (error) {
      debugPrint('[DesktopFullscreen] setFullScreen($value): $error');
    }
  }
}
