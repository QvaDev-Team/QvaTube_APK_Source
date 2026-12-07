import 'package:flutter/material.dart';

import '../theme/app_assets.dart';
import '../theme/season_branding.dart';

/// Pantalla de inicio (Splash).
///
/// Se mantiene visible hasta que se determina si el usuario va al login o
/// entra con su sesión directa. Muestra el icono de temporada que manda el
/// servidor (`/assets/favicon.png`, descargado y guardado por
/// [SeasonBranding]), igual que el logo del resto de la app, y cambia solo
/// cuando el servidor cambia de temporada. Sin copia guardada (primer
/// arranque sin red) se usa el icono incluido en el APK.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  static const double _size = 220;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: ListenableBuilder(
          listenable: Listenable.merge([
            AppAssets.revision,
            SeasonBranding.revision,
          ]),
          builder: (context, _) {
            final bundled = Image.asset(
              AppAssets.icon('512'),
              width: _size,
              height: _size,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
              errorBuilder: (context, error, stack) => Image.asset(
                'assets/icons/icon-512.png',
                width: _size,
                height: _size,
                fit: BoxFit.contain,
              ),
            );
            final downloaded = SeasonBranding.faviconFile;
            final Widget icon = downloaded == null
                ? bundled
                : Image.file(
                    downloaded,
                    width: _size,
                    height: _size,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    gaplessPlayback: true,
                    errorBuilder: (context, error, stack) => bundled,
                  );
            return ClipRRect(
              borderRadius: BorderRadius.circular(_size * 0.22),
              child: icon,
            );
          },
        ),
      ),
    );
  }
}
