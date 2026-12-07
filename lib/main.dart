import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:media_kit/media_kit.dart';

import 'core/config/app_config.dart';
import 'core/layout/responsive.dart';
import 'core/media/qva_video_player_platform.dart';
import 'core/network/api_providers.dart';
import 'core/network/response_cache.dart';
import 'core/platform/device_channel.dart';
import 'core/push/push_service.dart';
import 'core/router/router.dart';
import 'core/storage/app_preferences.dart';
import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'core/update/update_providers.dart';
import 'core/widgets/splash_screen.dart';
import 'core/platform/desktop_fullscreen.dart';
import 'features/auth/presentation/providers/auth_controller.dart';
import 'features/catalog/application/catalog_providers.dart';
import 'core/theme/season_branding.dart';
import 'features/home/presentation/widgets/media_player_screen.dart';
import 'features/catalog/domain/catalog_models.dart';
import 'features/share/received_store.dart';
import 'features/telegram/telegram_files.dart';
import 'features/telegram/telegram_service.dart';
import 'features/update/presentation/update_checker.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Reproductor: media_kit (libmpv) detrás de la API de video_player en
  // Android, Windows y Linux. En Android sustituye a ExoPlayer para poder
  // elegir pistas de audio y subtítulos internos (MKV/MP4) y dibujarlos.
  if (Platform.isAndroid || Platform.isWindows || Platform.isLinux) {
    MediaKit.ensureInitialized();
    QvaVideoPlayerPlatform.registerWith();
  }
  final preferences = await SharedPreferences.getInstance();

  // Escritorio: control de la ventana (pantalla completa del reproductor).
  await DesktopFullscreen.init();

  // Arte de temporada: la última que dijo el servidor (GET /api/season) y su
  // logo/icono guardados; sin eso, el arte incluido en el APK.
  await SeasonBranding.init(preferences);

  // En la tele (Google TV) todo se maneja con el mando: el foco se ve
  // siempre, sin esperar a la primera tecla.
  if (await DeviceChannel.detectTelevision()) {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  }

  runApp(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
      child: const QvaTubeApp(),
    ),
  );
}

class QvaTubeApp extends ConsumerStatefulWidget {
  const QvaTubeApp({super.key});

  @override
  ConsumerState<QvaTubeApp> createState() => _QvaTubeAppState();
}

class _QvaTubeAppState extends ConsumerState<QvaTubeApp>
    with WidgetsBindingObserver {
  bool _homeInitialLoadDone = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshSeason();
      // Restaura la sesión guardada (`GET /api/auth/me`) antes de decidir a
      // qué pantalla ir.
      ref.read(authControllerProvider.notifier).restoreSession();
      _showUpdateWelcome();
      _startPush();
      _warmOfflineCatalog();
      // Si el usuario conectó Telegram, se retoma su sesión en segundo plano.
      unawaited(ReceivedStore.instance.load());
      TelegramService.instance.restore(ref.read(sharedPreferencesProvider));
      // …y se carga la lista de archivos del bot en segundo plano para
      // retomar las descargas que quedaron en marcha.
      TelegramFiles.instance.preloadInBackground(() async {
        final config = await ref
            .read(siteConfigProvider.future)
            .catchError((_) => const SiteConfig());
        return config.botUsername ?? 'qvatube_bot';
      }, catalog: () => ref.read(catalogApiProvider).telegramFiles());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshSeason();
  }

  /// Temporada del servidor al abrir y al volver a primer plano. El icono
  /// del launcher solo se cambia sin nada reproduciéndose (algunos launchers
  /// cierran la app al cambiar de alias).
  void _refreshSeason() {
    SeasonBranding.refresh(
      canChangeIcon: !ActiveMediaSession.instance.hasActiveMedia,
    );
  }

  /// Notificaciones push (FCM). Al tocar una se abre Notificaciones (o el
  /// Modo creador si es un aviso `creator_*`); con la app abierta se
  /// refresca la lista y se avisa con un mensaje breve.
  /// Guarda en segundo plano la primera página de cada sección y los canales
  /// de TV (unos 100 KB) para poder verlos sin conexión aunque nunca se
  /// hayan abierto. Una vez por arranque y solo con conexión; espera unos
  /// segundos para no competir con la carga de Inicio.
  Future<void> _warmOfflineCatalog() async {
    await Future<void>.delayed(const Duration(seconds: 8));
    if (!mounted || OfflineStatus.offline.value) return;
    final api = ref.read(catalogApiProvider);
    const sections = [
      'popular',
      'movie',
      'series',
      'anime',
      'novela',
      'music',
      'book',
    ];
    for (final key in sections) {
      if (!mounted || OfflineStatus.offline.value) return;
      try {
        // Los mismos parámetros que la primera carga de CatalogTab.
        await api.catalog(categoryKey: key, page: 1, limit: 30, sort: 'date');
      } catch (_) {}
    }
    try {
      await api.tvChannels();
    } catch (_) {}
  }

  Future<void> _startPush() async {
    // También decide por dónde llega el aviso de versión nueva: push (tema
    // app-updates) o, sin push, la comprobación periódica. Nunca los dos.
    await PushService.start(
      prefs: ref.read(sharedPreferencesProvider),
      client: ref.read(apiClientProvider),
      onOpen: (message) {
        final type = message.data['type']?.toString() ?? '';
        // Push de "nueva versión" (lo manda el CI): banner de actualización.
        if (type == 'app_update') {
          recheckForUpdates();
          return;
        }
        ref.invalidate(notificationsProvider);
        ref
            .read(routerProvider)
            .push(
              type.startsWith('creator_')
                  ? '/cuenta/creador'
                  : '/cuenta/notificaciones',
            );
      },
      onForeground: (message) {
        // Con la app abierta el banner ya avisa de la versión nueva.
        if (message.data['type'] == 'app_update') {
          recheckForUpdates();
          return;
        }
        ref.invalidate(notificationsProvider);
        final title = message.notification?.title;
        final context = rootNavigatorKey.currentContext;
        if (title == null || context == null || !context.mounted) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(title),
            action: SnackBarAction(
              label: 'Ver',
              onPressed: () =>
                  ref.read(routerProvider).push('/cuenta/notificaciones'),
            ),
          ),
        );
      },
    );
    // Con sesión (también tras iniciarla), el backend recibe el token.
    ref.listenManual(authControllerProvider, (previous, next) {
      if (next.isAuthenticated && previous?.isAuthenticated != true) {
        PushService.registerWithBackend();
      }
    });
  }

  Future<void> _showUpdateWelcome() async {
    final version = await ref.read(appUpdateServiceProvider).installedVersion();
    if (version.versionCode <= 0) return;

    final prefs = ref.read(sharedPreferencesProvider);
    final previous = prefs.getInt(AppConfig.lastVersionCodeKey);
    final hasOpenedBefore = prefs.getBool(AppConfig.introSeenKey) ?? false;
    final justUpdated = previous == null
        ? hasOpenedBefore
        : version.versionCode > previous;

    await prefs.setInt(AppConfig.lastVersionCodeKey, version.versionCode);
    if (!justUpdated) return;

    final context = rootNavigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    await showAppVersionDialog(
      context,
      installedVersion: version,
      justUpdated: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final authState = ref.watch(authControllerProvider);

    // Si el usuario tiene sesión directa, precargamos los datos iniciales de
    // Inicio y mantenemos la splash hasta que la vista esté lista.
    var keepSplash = authState.status == AuthStatus.unknown;
    if (!keepSplash && authState.canBrowse && !_homeInitialLoadDone) {
      final recs = ref.watch(recommendationsProvider);
      final genres = ref.watch(homeGenresProvider);
      if (recs.isLoading && genres.isLoading) {
        keepSplash = true;
      } else {
        _homeInitialLoadDone = true;
      }
    }

    return MaterialApp.router(
      title: 'QvaTube',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.dark,
      routerConfig: router,
      // Carruseles y listas también se arrastran con el ratón (escritorio).
      scrollBehavior: const QvaScrollBehavior(),
      builder: (context, child) {
        // Evita que el tamaño de fuente del sistema rompa el diseño.
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: media.textScaler.clamp(
              minScaleFactor: 0.9,
              maxScaleFactor: 1.2,
            ),
          ),
          child: ColoredBox(
            color: AppColors.background,
            child: Stack(
              fit: StackFit.expand,
              children: [
                UpdateChecker(child: child ?? const SizedBox.shrink()),
                if (keepSplash) const SplashScreen(),
              ],
            ),
          ),
        );
      },
    );
  }
}
