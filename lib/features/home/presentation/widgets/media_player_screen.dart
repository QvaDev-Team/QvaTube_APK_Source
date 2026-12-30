import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_flutter/lucide_flutter.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import '../../../../core/media/music_preloader.dart';
import '../../../../core/media/playback_progress_store.dart';
import '../../../../core/media/qva_video_player_platform.dart';
import '../../../../core/network/api_providers.dart';
import '../../../../core/network/endpoints/media_endpoints.dart';
import '../../../../core/network/endpoints/playback_endpoints.dart';
import '../../../../core/platform/app_orientation.dart';
import '../../../../core/platform/desktop_fullscreen.dart';
import '../../../../core/platform/device_channel.dart';
import '../../../../core/router/router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text.dart';
import '../../../../core/widgets/app_cached_image.dart';
import '../../../../core/widgets/glass_surface.dart';
import '../../../catalog/application/catalog_providers.dart';
import '../../../catalog/domain/catalog_models.dart';

import 'player_gestures.dart';

/// Elemento reproducible (película, episodio, pista musical o libro).
class PlayableMediaItem {
  const PlayableMediaItem({
    required this.chatId,
    required this.msgId,
    required this.title,
    this.subtitle,
    this.posterUrl,
    this.fallbackPosterUrl,
    this.thumbnail,
    this.isAudio = false,
    this.isBook = false,
    this.initialPositionSeconds,
    this.localPath,
    this.movieTitle,
  });

  final int chatId;
  final int msgId;
  final String title;
  final String? subtitle;
  final String? posterUrl;

  /// Carátula de respaldo (p. ej. la del álbum cuando la pista individual no
  /// tiene `/cover/{chat}/{msg}`, o el archivo local de TDLib).
  final String? fallbackPosterUrl;

  /// Miniatura embebida en el mensaje de Telegram (disponible sin conexión).
  final Uint8List? thumbnail;

  final bool isAudio;
  final bool isBook;
  final double? initialPositionSeconds;

  /// Archivo ya descargado en el teléfono (p. ej. desde Telegram): se
  /// reproduce sin conexión y, si no es del catálogo ([chatId] 0), sin
  /// guardar progreso en el servidor.
  final String? localPath;

  /// Título del catálogo usado por /api/same-name para las películas.
  final String? movieTitle;

  /// `true` si no pertenece al catálogo de QvaTube (no hay progreso que
  /// guardar ni "visto" que marcar).
  bool get isOutsideCatalog => chatId == 0;

  static String _resolveUrl(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    if (raw.startsWith('file://')) return raw;
    return absoluteMediaUrl(raw);
  }

  /// Imagen para el reproductor, la notificación y la pantalla de bloqueo:
  /// el póster o la carátula del disco; en música sin carátula, la de la
  /// pista (`/cover/{chat}/{msg}`).
  String get artworkUrl {
    final primary = _resolveUrl(posterUrl);
    if (primary.isNotEmpty) return primary;
    final secondary = _resolveUrl(fallbackPosterUrl);
    if (secondary.isNotEmpty) return secondary;
    if (isAudio && !isOutsideCatalog) {
      return absoluteMediaUrl(MediaEndpoints.cover(chatId, msgId));
    }
    return '';
  }

  /// Widget de portada con respaldo en cascada: [artworkUrl] →
  /// [fallbackPosterUrl] → [thumbnail] en memoria → icono.
  Widget buildArtwork({required double iconSize}) {
    final iconFallback = ColoredBox(
      color: AppColors.surface,
      child: Center(
        child: Icon(
          isAudio ? Icons.music_note : Icons.movie_outlined,
          size: iconSize,
          color: AppColors.accent,
        ),
      ),
    );
    final thumb = thumbnail;
    final local = (thumb != null && thumb.isNotEmpty)
        ? Image.memory(thumb, fit: BoxFit.cover, gaplessPlayback: true)
        : iconFallback;

    final primary = artworkUrl;
    final secondary = _resolveUrl(fallbackPosterUrl);
    final Widget fallback = (secondary.isNotEmpty && secondary != primary)
        ? AppCachedImage(
            imageUrl: secondary,
            fit: BoxFit.cover,
            placeholder: local,
            errorWidget: local,
          )
        : local;

    if (primary.isEmpty) return fallback;
    return AppCachedImage(
      imageUrl: primary,
      fit: BoxFit.cover,
      placeholder: local,
      errorWidget: fallback,
    );
  }

  /// Clave de la posición guardada en el dispositivo (solo videos: la
  /// música y los libros no se reanudan a mitad).
  String? get progressKey => (isAudio || isBook)
      ? null
      : PlaybackProgressStore.keyFor(
          chatId: chatId,
          msgId: msgId,
          localPath: localPath,
        );

  String get streamUrl =>
      absoluteMediaUrl(PlaybackEndpoints.watch(chatId, msgId));

  String get readUrl => absoluteMediaUrl(PlaybackEndpoints.read(chatId, msgId));
}

/// Motivo por el que el servidor rechazó la reproducción antes de empezar
/// (comprobación previa con `HEAD /watch/...`, igual que `openPlayer` en la web).
enum PlaybackBlock {
  /// 403: se agotó el cupo de reproducciones online del plan.
  limit,

  /// 401: no hay sesión o caducó.
  auth,

  /// 503: el servicio de streaming está al máximo de capacidad.
  busy,
}

/// Controlador global de reproducción que permite mantener la música o película
/// activa en segundo plano (al salir de la pantalla del reproductor o minimizar
/// la app) y sincroniza las acciones con la barra de notificaciones del sistema.
class ActiveMediaSession extends ChangeNotifier with WidgetsBindingObserver {
  ActiveMediaSession._() {
    DeviceChannel.setMediaActionListener(_handleSystemMediaAction);
    WidgetsBinding.instance.addObserver(this);
  }

  /// En la tele no hay barra de notificaciones para parar la reproducción:
  /// al salir de la app (botón Inicio del mando) se pausa y se guarda el
  /// progreso. En el teléfono sigue sonando en segundo plano como siempre.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden &&
        state != AppLifecycleState.inactive &&
        state != AppLifecycleState.detached) {
      return;
    }
    // Al salir o minimizar la app se guarda dónde se quedó: si el sistema
    // la cierra en segundo plano, al volver se reanuda desde ahí.
    _saveCurrentProgress();
    if (!DeviceChannel.isTelevision) return;
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden) {
      return;
    }
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized || !ctrl.value.isPlaying) {
      return;
    }
    ctrl.pause();
    _saveCurrentProgress();
    _updateKeepScreenOn();
    _syncNotification(force: true);
    notifyListeners();
  }

  static final ActiveMediaSession instance = ActiveMediaSession._();

  VideoPlayerController? _controller;
  WidgetRef? _ref;
  List<PlayableMediaItem> _playlist = const [];
  int _currentIndex = 0;
  bool _loading = false;
  List<SameNameFile> _qualityFiles = const [];
  bool _checkingQuality = false;
  ({double seconds, bool playing})? _qualityResume;
  String? _error;
  String? _errorDetail;
  PlaybackBlock? _block;
  int _resetInSeconds = 0;
  bool _isMuted = false;
  double _playbackSpeed = 1.0;
  bool _markedWatched = false;
  bool _useWebViewFallback = false;
  bool _screenOpen = false;
  Timer? _progressSaveTimer;
  bool? _lastNotifiedPlaying;
  int? _lastNotifiedIndex;
  bool _keepScreenOn = false;

  /// Precarga de la siguiente pista de música (ver [MusicPreloader]).
  final MusicPreloader _preloader = MusicPreloader();

  /// Destino del último salto (±10 s o barra): los toques seguidos suman
  /// desde aquí aunque la posición del reproductor aún no se haya
  /// actualizado.
  Duration? _seekTarget;
  Timer? _seekCheck;

  /// Aviso puntual para la pantalla del reproductor (se lee una vez).
  String? _notice;

  /// Devuelve y borra el aviso pendiente.
  String? takeNotice() {
    final value = _notice;
    _notice = null;
    return value;
  }

  VideoPlayerController? get controller => _controller;
  List<PlayableMediaItem> get playlist => _playlist;
  int get currentIndex => _currentIndex;
  bool get loading => _loading;
  List<SameNameFile> get qualityFiles => _qualityFiles;
  bool get checkingQuality => _checkingQuality;
  String? get error => _error;

  /// Mensaje técnico del reproductor (ExoPlayer) para diagnosticar el fallo.
  String? get errorDetail => _errorDetail;
  PlaybackBlock? get block => _block;

  /// Segundos hasta que se reinicia el cupo (cabecera `X-Reset-In-Seconds`).
  int get resetInSeconds => _resetInSeconds;
  bool get isMuted => _isMuted;
  double get playbackSpeed => _playbackSpeed;
  bool get useWebViewFallback => _useWebViewFallback;
  bool get isScreenOpen => _screenOpen;

  // ── Pistas de audio (películas y series con doble audio) ─────────────

  static const String _audioLanguageKey = 'qvatube.audio_language';

  List<VideoAudioTrack> _audioTracks = const [];

  /// Pistas de audio del video actual. Vacía si el formato o la plataforma
  /// no lo permiten; el selector solo se muestra con 2 o más.
  List<VideoAudioTrack> get audioTracks => _audioTracks;

  static const String _subtitleKey = 'qvatube.subtitle_language';

  List<SubtitleTrack> _subtitleTracks = const [];
  String _subtitleId = 'no';
  StreamSubscription<Tracks>? _tracksSub;
  bool _audioPrefApplied = false;
  bool _subtitlePrefApplied = false;

  /// Subtítulos internos del video (MKV/MP4). Vacía si no trae.
  List<SubtitleTrack> get subtitleTracks => _subtitleTracks;

  /// Id de la pista de subtítulos activa (`no` = desactivados).
  String get subtitleId => _subtitleId;

  /// `Player` de media_kit del video actual (null con otro backend).
  Player? get _mkPlayer {
    final ctrl = _controller;
    if (ctrl == null) return null;
    // `playerId` es el id que devolvió nuestro QvaVideoPlayerPlatform al
    // crear el reproductor: es la única forma de llegar a su Player.
    // ignore: invalid_use_of_visible_for_testing_member
    return QvaVideoPlayerPlatform.current?.playerOf(ctrl.playerId);
  }

  static bool _realTrack(String id) => id != 'auto' && id != 'no';

  /// Lee las pistas de audio y subtítulos (en streaming pueden llegar un
  /// poco después de empezar) y aplica las preferencias guardadas: el
  /// idioma de audio elegido antes ("Latino"…) y los subtítulos.
  Future<void> _watchTracks(VideoPlayerController controller) async {
    _audioTracks = const [];
    _subtitleTracks = const [];
    _subtitleId = 'no';
    _audioPrefApplied = false;
    _subtitlePrefApplied = false;
    await _tracksSub?.cancel();
    _tracksSub = null;
    final player = _mkPlayer;
    if (player != null) {
      _tracksSub = player.stream.tracks.listen(
        (_) => unawaited(_refreshTracks(controller)),
      );
    }
    await _refreshTracks(controller);
  }

  Future<void> _refreshTracks(VideoPlayerController controller) async {
    if (!identical(controller, _controller)) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      var audio = controller.isAudioTrackSupportAvailable()
          ? await controller.getAudioTracks()
          : const <VideoAudioTrack>[];
      if (!_audioPrefApplied && audio.length > 1) {
        _audioPrefApplied = true;
        final wanted = prefs.getString(_audioLanguageKey);
        final match = wanted == null
            ? null
            : audio.where((t) => audioTrackKey(t) == wanted).firstOrNull;
        if (match != null && !match.isSelected) {
          await controller.selectAudioTrack(match.id);
          audio = await controller.getAudioTracks();
        }
      }

      final player = _mkPlayer;
      var subs = const <SubtitleTrack>[];
      if (player != null) {
        subs = [
          for (final t in player.state.tracks.subtitle)
            if (_realTrack(t.id)) t,
        ];
        if (!_subtitlePrefApplied && subs.isNotEmpty) {
          _subtitlePrefApplied = true;
          final wanted = prefs.getString(_subtitleKey);
          if (wanted == 'off') {
            await player.setSubtitleTrack(SubtitleTrack.no());
          } else if (wanted != null) {
            final match = subs
                .where((t) => (t.language ?? '').toLowerCase() == wanted)
                .firstOrNull;
            if (match != null) await player.setSubtitleTrack(match);
          }
        }
        _subtitleId = _resolveSubtitle(player, subs);
      }

      if (!identical(controller, _controller)) return;
      _audioTracks = audio;
      _subtitleTracks = subs;
      notifyListeners();
    } catch (_) {
      // Formato sin información de pistas: no hay selector.
    }
  }

  /// Pista de subtítulos que se está viendo. Con "auto", mpv muestra la
  /// marcada por defecto (o ninguna).
  static String _resolveSubtitle(Player player, List<SubtitleTrack> subs) {
    final id = player.state.track.subtitle.id;
    if (id != 'auto') return id;
    return subs.where((t) => t.isDefault == true).firstOrNull?.id ?? 'no';
  }

  /// Activa unos subtítulos ([track] null = desactivarlos) y lo recuerda.
  Future<void> selectSubtitle(SubtitleTrack? track) async {
    final player = _mkPlayer;
    if (player == null) return;
    await player.setSubtitleTrack(track ?? SubtitleTrack.no());
    _subtitleId = track?.id ?? 'no';
    final prefs = await SharedPreferences.getInstance();
    final lang = (track?.language ?? '').toLowerCase();
    if (track == null) {
      await prefs.setString(_subtitleKey, 'off');
    } else if (lang.isNotEmpty && lang != 'und') {
      await prefs.setString(_subtitleKey, lang);
    }
    notifyListeners();
  }

  /// Cambia de pista y la recuerda para los próximos videos.
  Future<void> selectAudioTrack(VideoAudioTrack track) async {
    final ctrl = _controller;
    if (ctrl == null) return;
    try {
      await ctrl.selectAudioTrack(track.id);
      final prefs = await SharedPreferences.getInstance();
      final key = audioTrackKey(track);
      // Sin idioma ni nombre útil no hay nada que recordar.
      if (key == null) {
        await prefs.remove(_audioLanguageKey);
      } else {
        await prefs.setString(_audioLanguageKey, key);
      }
      _audioTracks = await ctrl.getAudioTracks();
      notifyListeners();
    } catch (_) {}
  }

  /// Clave con la que se recuerda la preferencia: el idioma o, si la pista
  /// no lo trae, su nombre.
  static String? audioTrackKey(VideoAudioTrack t) {
    final lang = t.language?.toLowerCase() ?? '';
    if (lang.isNotEmpty && lang != 'und') return 'lang:$lang';
    final label = (t.label ?? '').trim().toLowerCase();
    if (label.isEmpty || isGenericAudioLabel(label)) return null;
    return 'label:$label';
  }

  /// Etiquetas que ExoPlayer pone sin decir el idioma ("Stereo", "5.1").
  static bool isGenericAudioLabel(String label) => RegExp(
    r'^(stereo|mono|surround|audio|[0-9.]+ ?(ch|channels?)?)( [0-9.]+)?$',
    caseSensitive: false,
  ).hasMatch(label.trim());

  bool get hasActiveMedia =>
      _playlist.isNotEmpty && (_controller != null || _loading);

  PlayableMediaItem? get currentItem =>
      (_playlist.isNotEmpty &&
          _currentIndex >= 0 &&
          _currentIndex < _playlist.length)
      ? _playlist[_currentIndex]
      : null;

  bool get hasPrevious => _currentIndex > 0;
  bool get hasNext => _currentIndex < _playlist.length - 1;

  bool get isPlaying =>
      _controller != null &&
      _controller!.value.isInitialized &&
      _controller!.value.isPlaying;

  void attachRef(WidgetRef ref) {
    _ref = ref;
  }

  void setScreenOpen(bool open) {
    if (_screenOpen == open) return;
    _screenOpen = open;
    WidgetsBinding.instance.addPostFrameCallback((_) => notifyListeners());
  }

  void setUseWebViewFallback(bool value) {
    _useWebViewFallback = value;
    notifyListeners();
  }

  Future<void> startPlaylist(
    List<PlayableMediaItem> items, {
    int initialIndex = 0,
  }) async {
    if (items.isEmpty) return;
    final targetIdx = initialIndex.clamp(0, items.length - 1);

    // Si ya se está reproduciendo exactamente el mismo ítem, reutilizar la sesión.
    final current = currentItem;
    final requested = items[targetIdx];
    if (_loading &&
        current != null &&
        current.chatId == requested.chatId &&
        current.msgId == requested.msgId) {
      return;
    }
    if (current != null &&
        _controller != null &&
        _controller!.value.isInitialized &&
        current.chatId == requested.chatId &&
        current.msgId == requested.msgId) {
      _playlist = items;
      _currentIndex = targetIdx;
      _checkingQuality = false;
      if (_qualityFiles.isEmpty) unawaited(_loadQualityFiles(requested));
      notifyListeners();
      _syncNotification(force: true);
      return;
    }

    _saveCurrentProgress();
    _preloader.cancel();
    _playlist = items;
    _currentIndex = targetIdx;
    _qualityFiles = const [];
    _checkingQuality = false;
    _qualityResume = null;
    unawaited(_loadQualityFiles(requested));
    await initCurrentItem();
  }

  Future<void> _loadQualityFiles(PlayableMediaItem item) async {
    final title = item.movieTitle;
    final ref = _ref;
    if (title == null || ref == null) return;
    try {
      final files = await ref
          .read(catalogApiProvider)
          .sameNameFiles(categoryKey: 'movie', title: title);
      if (currentItem?.movieTitle != title) return;
      _qualityFiles = SameNameFile.qualityOptions(files);
      notifyListeners();
    } catch (_) {
      // Si no se puede consultar el catálogo, la reproducción actual sigue.
    }
  }

  Future<void> changeQuality(SameNameFile file) async {
    final current = currentItem;
    final controller = _controller;
    if (current == null ||
        controller == null ||
        !controller.value.isInitialized ||
        _loading ||
        _checkingQuality ||
        (current.chatId == file.chatId && current.msgId == file.msgId)) {
      return;
    }
    final target = PlayableMediaItem(
      chatId: file.chatId,
      msgId: file.msgId,
      title: current.title,
      subtitle: current.subtitle,
      posterUrl: current.posterUrl,
      fallbackPosterUrl: current.fallbackPosterUrl,
      movieTitle: current.movieTitle,
    );
    _checkingQuality = true;
    notifyListeners();
    final block = await _preflight(target);
    if (currentItem != current || _controller != controller) return;
    if (block != null) {
      _checkingQuality = false;
      _notice = switch (block) {
        PlaybackBlock.limit => 'Alcanzaste el límite de reproducciones de tu plan. Se mantiene la calidad actual.',
        PlaybackBlock.auth =>
          'Tu sesión caducó. Inicia sesión para cambiar de calidad.',
        PlaybackBlock.busy =>
          'El servicio está saturado. Intenta cambiar de calidad más tarde.',
      };
      notifyListeners();
      return;
    }
    // La posición que publica el widget puede tener hasta un intervalo de
    // retraso. Tomamos el instante del reproductor justo antes del cambio.
    var position = controller.value.position;
    try {
      position = await controller.position ?? position;
    } catch (_) {}
    if (currentItem != current || _controller != controller) return;
    _checkingQuality = false;
    _saveCurrentProgress();
    _qualityResume ??= (
      seconds: position.inMilliseconds / 1000,
      playing: controller.value.isPlaying,
    );
    _playlist = [
      for (var index = 0; index < _playlist.length; index++)
        index == _currentIndex ? target : _playlist[index],
    ];
    _loading = true;
    await initCurrentItem(preflightDone: true);
  }

  Map<String, String> _buildAuthHeaders() {
    final ref = _ref;
    if (ref == null) return const <String, String>{};
    final cookie = ref.read(apiClientProvider).sessionCookie;
    if (cookie != null && cookie.isNotEmpty) {
      return <String, String>{'Cookie': 'qva_session=$cookie'};
    }
    return const <String, String>{};
  }

  Future<void> initCurrentItem({bool preflightDone = false}) async {
    final item = currentItem;
    if (item == null) return;
    final qualityResume = _qualityResume;
    _progressSaveTimer?.cancel();
    _seekCheck?.cancel();
    _seekTarget = null;
    _markedWatched = false;
    _useWebViewFallback = false;
    _audioTracks = const [];
    _subtitleTracks = const [];

    final prev = _controller;
    _controller = null;
    prev?.removeListener(_onControllerUpdate);
    unawaited(_tracksSub?.cancel());
    _tracksSub = null;
    await prev?.dispose();

    if (currentItem != item) return;

    if (item.isBook) {
      _loading = false;
      _error = null;
      _block = null;
      _useWebViewFallback = true;
      await DeviceChannel.clearMediaNotification();
      notifyListeners();
      return;
    }

    _loading = true;
    _error = null;
    _errorDetail = null;
    _block = null;
    notifyListeners();

    // Pista ya precargada: suena al instante desde el archivo local.
    final local = item.localPath != null
        ? File(item.localPath!)
        : item.isAudio
        ? await _preloader.completedFile(item.chatId, item.msgId)
        : null;
    if (currentItem != item) return;

    final block = local != null || preflightDone
        ? null
        : await _preflight(item);
    if (currentItem != item) return;
    if (block != null) {
      _loading = false;
      _block = block;
      await DeviceChannel.clearMediaNotification();
      notifyListeners();
      return;
    }

    try {
      // 1) Lo guardado en este dispositivo (funciona sin red y con archivos
      //    descargados); 2) la posición que trae la ficha ("Continuar
      //    viendo"); 3) la del servidor.
      var startSeconds =
          qualityResume?.seconds ??
          await PlaybackProgressStore.read(item.progressKey) ??
          item.initialPositionSeconds ??
          0;
      if (currentItem != item) return;
      final ref = _ref;
      if (local == null &&
          qualityResume == null &&
          startSeconds <= 0 &&
          ref != null &&
          !item.isOutsideCatalog) {
        startSeconds = await ref
            .read(catalogApiProvider)
            .getProgress(chatId: item.chatId, msgId: item.msgId);
        if (currentItem != item) return;
      }

      final options = VideoPlayerOptions(allowBackgroundPlayback: true);
      QvaVideoPlayerPlatform.audioOnlyNext = item.isAudio;
      final controller = local != null
          ? VideoPlayerController.file(local, videoPlayerOptions: options)
          : VideoPlayerController.networkUrl(
              Uri.parse(item.streamUrl),
              httpHeaders: _buildAuthHeaders(),
              videoPlayerOptions: options,
            );
      _controller = controller;
      await controller.initialize();
      if (_controller != controller || currentItem != item) return;
      await controller.setPlaybackSpeed(_playbackSpeed);
      await controller.setVolume(qualityResume != null || _isMuted ? 0 : 1);
      if (_controller != controller || currentItem != item) return;

      final durationSeconds = controller.value.duration.inMilliseconds / 1000;
      if (qualityResume != null &&
          durationSeconds > 0 &&
          startSeconds >= durationSeconds) {
        // Otra versión puede tener unos segundos menos (créditos, cortes).
        startSeconds = (durationSeconds - 1)
            .clamp(0, durationSeconds)
            .toDouble();
      }
      final resume =
          startSeconds >
              (qualityResume == null
                  ? PlaybackProgressStore.minResumeSeconds
                  : 0) &&
          (durationSeconds <= 0 ||
              startSeconds <
                  durationSeconds -
                      (qualityResume == null
                          ? PlaybackProgressStore.endMarginSeconds
                          : 0));
      final resumeAt = Duration(milliseconds: (startSeconds * 1000).round());
      if (resume) await controller.seekTo(resumeAt);
      if (_controller != controller || currentItem != item) return;

      if (qualityResume == null) controller.addListener(_onControllerUpdate);
      if (qualityResume?.playing != false) {
        await controller.play();
        if (resume && qualityResume == null) {
          unawaited(_ensureResumed(controller, resumeAt));
        }
      }
      if (qualityResume != null && resume) {
        // Hay motores que notifican el seek antes de que el stream haya
        // saltado realmente. Verificamos la posición antes de mostrarlo.
        await _confirmQualityPosition(controller, resumeAt);
      }
      if (_controller != controller || currentItem != item) return;
      if (qualityResume != null) await controller.setVolume(_isMuted ? 0 : 1);
      if (_controller != controller || currentItem != item) return;
      if (qualityResume != null) controller.addListener(_onControllerUpdate);
      _qualityResume = null;

      _loading = false;
      if (qualityResume != null) _ref?.invalidate(planUsageProvider);
      _updateKeepScreenOn();
      notifyListeners();
      _syncNotification(force: true);
      if (!item.isAudio) unawaited(_watchTracks(controller));

      // Cada 5 s en el dispositivo; cada 15 s también en el servidor.
      var tick = 0;
      _progressSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        tick++;
        final toServer = tick % 3 == 0;
        _saveCurrentProgress(server: toServer);
        if (toServer) _syncNotification(force: true);
      });
    } catch (e) {
      if (currentItem != item) return;
      if (qualityResume != null) {
        try {
          await _controller?.pause();
        } catch (_) {}
        if (currentItem != item) return;
      }
      _loading = false;
      _error = qualityResume == null
          ? 'No se pudo iniciar la reproducción directa de este formato.'
          : 'No se pudo cambiar de calidad conservando tu posición. Pulsa Reintentar para continuar desde donde estabas.';
      _errorDetail = e is PlatformException
          ? [e.code, e.message, e.details]
                .whereType<Object>()
                .map((v) => v.toString())
                .where((v) => v.isNotEmpty)
                .join(' · ')
          : e.toString();
      debugPrint('Reproducción fallida (${item.streamUrl}): $_errorDetail');
      notifyListeners();
    }
  }

  Future<void> _confirmQualityPosition(
    VideoPlayerController controller,
    Duration target,
  ) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (_controller != controller) return;
      final position = await controller.position;
      if (position != null &&
          (position - target).abs() <= const Duration(seconds: 2)) {
        // Algunos motores completan el salto antes de reiniciar el búfer.
        await Future<void>.delayed(const Duration(milliseconds: 350));
        if (_controller != controller) return;
        final confirmed = await controller.position;
        if (confirmed != null &&
            (confirmed - target).abs() <= const Duration(seconds: 2)) {
          return;
        }
      }
      await controller.seekTo(target);
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }
    if (_controller != controller) return;
    final position = await controller.position;
    if (position == null ||
        (position - target).abs() > const Duration(seconds: 2)) {
      throw StateError('El archivo no respondió al salto de reproducción.');
    }
  }

  /// Pregunta al servidor si se puede reproducir antes de abrir el
  /// reproductor: si no, ExoPlayer solo da un error genérico de "formato".
  /// Ante un fallo de red o un código no previsto se deja seguir y que el
  /// reproductor muestre su propio error.
  Future<PlaybackBlock?> _preflight(PlayableMediaItem item) async {
    final ref = _ref;
    if (ref == null) return null;
    try {
      final response = await ref
          .read(apiClientProvider)
          .dio
          .head<void>(
            item.streamUrl,
            options: Options(
              validateStatus: (_) => true,
              receiveTimeout: const Duration(seconds: 15),
            ),
          );
      switch (response.statusCode) {
        case 403:
          _resetInSeconds =
              int.tryParse(
                response.headers.value('x-reset-in-seconds') ?? '',
              ) ??
              0;
          return PlaybackBlock.limit;
        case 401:
          return PlaybackBlock.auth;
        case 503:
          return PlaybackBlock.busy;
      }
    } catch (_) {}
    return null;
  }

  void _onControllerUpdate() {
    final ctrl = _controller;
    final item = currentItem;
    if (ctrl == null || !ctrl.value.isInitialized || item == null) return;

    final pos = ctrl.value.position.inSeconds;
    final dur = ctrl.value.duration.inSeconds;

    if (!_markedWatched &&
        !item.isOutsideCatalog &&
        dur > 30 &&
        pos >= dur * 0.9) {
      _markedWatched = true;
      _ref
          ?.read(catalogApiProvider)
          .markWatched(chatId: item.chatId, msgId: item.msgId);
    }

    // Pasar automáticamente al siguiente episodio/pista al terminar.
    if (dur > 0 &&
        ctrl.value.position >= ctrl.value.duration &&
        !ctrl.value.isPlaying &&
        hasNext) {
      changeItem(_currentIndex + 1);
      return;
    }

    _maybePreloadNext(ctrl, item);
    _updateKeepScreenOn();
    _syncNotification();
    notifyListeners();
  }

  /// Como la web: con la pista actual sonando desde hace unos segundos, se
  /// descarga la siguiente para que el cambio de pista no tenga cortes.
  void _maybePreloadNext(VideoPlayerController ctrl, PlayableMediaItem item) {
    if (!item.isAudio || !hasNext || !ctrl.value.isPlaying) return;
    final seconds = ctrl.value.position.inMilliseconds / 1000.0;
    if (seconds < MusicPreloader.startAfterSeconds) return;
    final next = _playlist[_currentIndex + 1];
    if (!next.isAudio) return;
    _preloader.preload(
      chatId: next.chatId,
      msgId: next.msgId,
      url: next.streamUrl,
      headers: _buildAuthHeaders(),
    );
  }

  /// Pantalla siempre encendida solo mientras suena un video.
  void _updateKeepScreenOn() {
    final ctrl = _controller;
    final item = currentItem;
    final want =
        ctrl != null &&
        ctrl.value.isInitialized &&
        ctrl.value.isPlaying &&
        item != null &&
        !item.isAudio &&
        !item.isBook;
    if (want == _keepScreenOn) return;
    _keepScreenOn = want;
    DeviceChannel.setKeepScreenOn(want);
  }

  void _syncNotification({bool force = false}) {
    final ctrl = _controller;
    final item = currentItem;
    if (ctrl == null ||
        !ctrl.value.isInitialized ||
        item == null ||
        item.isBook) {
      return;
    }

    final playing = ctrl.value.isPlaying;
    if (!force &&
        _lastNotifiedPlaying == playing &&
        _lastNotifiedIndex == _currentIndex) {
      return;
    }

    _lastNotifiedPlaying = playing;
    _lastNotifiedIndex = _currentIndex;

    DeviceChannel.updateMediaNotification(
      title: item.title,
      subtitle: item.subtitle,
      isPlaying: playing,
      hasNext: hasNext,
      hasPrevious: hasPrevious,
      positionMs: ctrl.value.position.inMilliseconds,
      durationMs: ctrl.value.duration.inMilliseconds,
      artworkUrl: item.artworkUrl,
    );
  }

  void _handleSystemMediaAction(String action, int? positionMs) {
    switch (action) {
      case 'playPause':
        playPause();
      case 'next':
        if (hasNext) changeItem(_currentIndex + 1);
      case 'previous':
        if (hasPrevious) changeItem(_currentIndex - 1);
      case 'stop':
        stopAndClose();
      case 'seek':
        if (positionMs != null) {
          seekTo(Duration(milliseconds: positionMs));
        }
    }
  }

  void playPause() {
    if (_qualityResume != null) return;
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    if (ctrl.value.isPlaying) {
      ctrl.pause();
      _saveCurrentProgress();
    } else {
      ctrl.play();
    }
    _updateKeepScreenOn();
    _syncNotification(force: true);
    notifyListeners();
  }

  void seekRelative(int deltaSeconds) {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    // Toques seguidos suman desde el último destino, no desde una posición
    // que el reproductor todavía no actualizó.
    final base = _seekTarget ?? ctrl.value.position;
    seekTo(base + Duration(seconds: deltaSeconds));
  }

  void seekTo(Duration position) {
    if (_qualityResume != null) return;
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) return;
    final max = ctrl.value.duration;
    var target = position < Duration.zero ? Duration.zero : position;
    if (max > Duration.zero && target > max) target = max;
    _seekTarget = target;
    ctrl.seekTo(target);
    _checkSeek(ctrl, target);
    _syncNotification(force: true);
    notifyListeners();
  }

  /// Si tras el salto el reproductor volvió al principio, el archivo no
  /// permite saltar (le falta el índice de búsqueda): se avisa en vez de
  /// dejar al usuario sin saber por qué empezó de nuevo.
  void _checkSeek(VideoPlayerController ctrl, Duration target) {
    _seekCheck?.cancel();
    _seekCheck = Timer(const Duration(milliseconds: 2500), () {
      _seekTarget = null;
      if (_controller != ctrl || !ctrl.value.isInitialized) return;
      if (ctrl.value.isBuffering) return; // aún cargando el punto pedido
      final pos = ctrl.value.position;
      if (target.inSeconds >= 20 && pos < const Duration(seconds: 8)) {
        _notice =
            'Este archivo no permite adelantar ni retroceder: el '
            'reproductor vuelve al inicio. Repórtalo desde la ficha para '
            'que lo revisemos.';
        notifyListeners();
      }
    });
  }

  Future<void> setPlaybackSpeed(double speed) async {
    _playbackSpeed = speed;
    await _controller?.setPlaybackSpeed(speed);
    notifyListeners();
  }

  Future<void> toggleMute() async {
    _isMuted = !_isMuted;
    await _controller?.setVolume(_isMuted ? 0 : 1);
    notifyListeners();
  }

  void changeItem(int newIndex) {
    if (newIndex < 0 || newIndex >= _playlist.length) return;
    _saveCurrentProgress();
    _qualityResume = null;
    _checkingQuality = false;
    _qualityFiles = const [];
    _currentIndex = newIndex;
    unawaited(_loadQualityFiles(_playlist[newIndex]));
    initCurrentItem();
  }

  /// Algunos reproductores (libmpv en streaming, sobre todo en escritorio)
  /// ignoran el salto pedido antes de empezar a sonar y arrancan desde 0:
  /// se comprueba y, si hace falta, se vuelve a saltar.
  Future<void> _ensureResumed(
    VideoPlayerController ctrl,
    Duration target,
  ) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      if (_controller != ctrl || !ctrl.value.isInitialized) return;
      final pos = ctrl.value.position;
      if (pos >= target - const Duration(seconds: 5)) return;
      // El usuario ya movió la barra: no pisar su elección.
      if (_seekTarget != null) return;
      if (ctrl.value.isBuffering && pos > Duration.zero) continue;
      await ctrl.seekTo(target);
    }
  }

  void _saveCurrentProgress({bool server = true}) {
    if (_qualityResume != null) return;
    final ctrl = _controller;
    final item = currentItem;
    if (ctrl == null || !ctrl.value.isInitialized || item == null) return;
    final pos = ctrl.value.position.inMilliseconds / 1000.0;
    final dur = ctrl.value.duration.inMilliseconds / 1000.0;

    // Copia local: también para descargas y archivos fuera del catálogo.
    unawaited(
      PlaybackProgressStore.save(
        item.progressKey,
        positionSeconds: pos,
        durationSeconds: dur > 0 ? dur : null,
      ),
    );

    final ref = _ref;
    if (!server || ref == null || item.isOutsideCatalog) return;
    if (pos <= 3) return;

    ref
        .read(catalogApiProvider)
        .saveProgress(
          chatId: item.chatId,
          msgId: item.msgId,
          positionSeconds: pos,
          durationSeconds: dur > 0 ? dur : null,
          kind: item.isAudio ? 'audio' : 'video',
        );
  }

  Future<void> stopAndClose() async {
    _progressSaveTimer?.cancel();
    _seekCheck?.cancel();
    _seekTarget = null;
    _preloader.cancel();
    _saveCurrentProgress();
    final ref = _ref;
    if (ref != null) {
      ref.invalidate(continueWatchingProvider);
      ref.invalidate(planUsageProvider);
    }

    final prev = _controller;
    _controller = null;
    _playlist = const [];
    _qualityResume = null;
    _checkingQuality = false;
    _qualityFiles = const [];
    _currentIndex = 0;
    _loading = false;
    _error = null;
    _block = null;
    _lastNotifiedPlaying = null;
    _lastNotifiedIndex = null;

    prev?.removeListener(_onControllerUpdate);
    unawaited(_tracksSub?.cancel());
    _tracksSub = null;
    await prev?.dispose();
    _updateKeepScreenOn();
    await DeviceChannel.clearMediaNotification();
    notifyListeners();
  }
}

/// Abre el reproductor multimedia de QvaTube en pantalla completa.
Future<void> openMediaPlayer(
  BuildContext context, {
  required List<PlayableMediaItem> playlist,
  int initialIndex = 0,
}) async {
  if (playlist.isEmpty) return;
  final nav =
      rootNavigatorKey.currentState ??
      Navigator.of(context, rootNavigator: true);
  await nav.push<void>(
    MaterialPageRoute(
      builder: (context) => MediaPlayerScreen(
        playlist: playlist,
        initialIndex: initialIndex.clamp(0, playlist.length - 1),
      ),
    ),
  );
}

/// Barra flotante en la parte inferior de la app cuando el usuario sale de la
/// pantalla del reproductor sin detener la reproducción.
class MiniMediaPlayerBar extends ConsumerWidget {
  const MiniMediaPlayerBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListenableBuilder(
      listenable: ActiveMediaSession.instance,
      builder: (context, _) {
        final session = ActiveMediaSession.instance;
        session.attachRef(ref);
        final item = session.currentItem;
        if (!session.hasActiveMedia ||
            session.isScreenOpen ||
            item == null ||
            item.isBook) {
          return const SizedBox.shrink();
        }

        final ctrl = session.controller;
        final initialized = ctrl != null && ctrl.value.isInitialized;
        final pos = initialized ? ctrl.value.position.inMilliseconds : 0;
        final dur = initialized ? ctrl.value.duration.inMilliseconds : 0;
        final progress = dur > 0 ? (pos / dur).clamp(0.0, 1.0) : 0.0;

        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 650),
              child: GlassSurface(
                blur: false,
                child: InkWell(
                  onTap: () => openMediaPlayer(
                    context,
                    playlist: session.playlist,
                    initialIndex: session.currentIndex,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (initialized && dur > 0)
                        LinearProgressIndicator(
                          value: progress,
                          minHeight: 2,
                          backgroundColor: Colors.white12,
                          color: AppColors.accent,
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: SizedBox(
                                width: 40,
                                height: 40,
                                child: item.buildArtwork(iconSize: 20),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.body(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  if (item.subtitle != null &&
                                      item.subtitle!.isNotEmpty)
                                    Text(
                                      item.subtitle!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyles.body(
                                        fontSize: 11,
                                        color: AppColors.textMuted,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (session.hasPrevious)
                              IconButton(
                                onPressed: () => session.changeItem(
                                  session.currentIndex - 1,
                                ),
                                tooltip: 'Anterior',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.skip_previous,
                                  color: Colors.white,
                                  size: 22,
                                ),
                              ),
                            IconButton(
                              onPressed: session.playPause,
                              tooltip: session.isPlaying
                                  ? 'Pausar'
                                  : 'Reproducir',
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                session.isPlaying
                                    ? Icons.pause
                                    : Icons.play_arrow,
                                color: AppColors.accent,
                                size: 26,
                              ),
                            ),
                            if (session.hasNext)
                              IconButton(
                                onPressed: () => session.changeItem(
                                  session.currentIndex + 1,
                                ),
                                tooltip: 'Siguiente',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.skip_next,
                                  color: Colors.white,
                                  size: 22,
                                ),
                              ),
                            IconButton(
                              onPressed: session.stopAndClose,
                              visualDensity: VisualDensity.compact,
                              tooltip: 'Detener reproducción',
                              icon: const Icon(
                                Icons.close,
                                color: AppColors.textMuted,
                                size: 20,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class MediaPlayerScreen extends ConsumerStatefulWidget {
  const MediaPlayerScreen({
    super.key,
    required this.playlist,
    this.initialIndex = 0,
  });

  final List<PlayableMediaItem> playlist;
  final int initialIndex;

  @override
  ConsumerState<MediaPlayerScreen> createState() => _MediaPlayerScreenState();
}

class _MediaPlayerScreenState extends ConsumerState<MediaPlayerScreen> {
  final ActiveMediaSession _session = ActiveMediaSession.instance;
  Timer? _hideControlsTimer;

  /// Foco del reproductor para el mando de la tele / teclado.
  final FocusNode _keyFocus = FocusNode(debugLabel: 'player-keys');
  final FocusNode _playFocus = FocusNode(debugLabel: 'player-play');

  bool _showControls = true;
  // En la tele la pantalla ya es horizontal: sin márgenes de teléfono.
  bool _isLandscape = DeviceChannel.isTelevision;
  double? _draggingSeconds;

  @override
  void initState() {
    super.initState();
    _session.attachRef(ref);
    _session.setScreenOpen(true);
    _session.addListener(_onSessionChanged);
    _session.startPlaylist(widget.playlist, initialIndex: widget.initialIndex);
    _scheduleHideControls();
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    _keyFocus.dispose();
    _playFocus.dispose();
    _session.removeListener(_onSessionChanged);
    _session.setScreenOpen(false);
    _restoreSystemUi();
    super.dispose();
  }

  /// `true` desde que la sesión tuvo algo cargando o sonando en esta
  /// pantalla. Antes de eso, un aviso de la sesión "sin medio" es solo el
  /// arranque (p. ej. el aviso de `setScreenOpen`, que llega en el siguiente
  /// frame) y no debe cerrar la pantalla: pasaba al abrir un archivo local
  /// y el video seguía sonando sin pantalla.
  bool _hadMedia = false;

  void _onSessionChanged() {
    if (!mounted) return;
    final active = _session.hasActiveMedia || _session.useWebViewFallback;
    if (active) {
      _hadMedia = true;
    } else if (_hadMedia && _session.currentItem == null) {
      Navigator.of(context).maybePop();
      return;
    }
    final notice = _session.takeNotice();
    if (notice != null) {
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(notice), duration: const Duration(seconds: 6)),
        );
    }
    setState(() {});
  }

  Future<void> _restoreSystemUi() async {
    // En escritorio: al cerrar el reproductor la ventana sale de pantalla
    // completa.
    if (DeviceChannel.isDesktop) {
      await DesktopFullscreen.set(false);
      return;
    }
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await AppOrientation.set([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
  }

  Future<void> _toggleLandscape() async {
    if (DeviceChannel.isDesktop) {
      // Windows/Linux/macOS: no hay orientación ni modo inmersivo; se pone
      // la propia ventana a pantalla completa.
      final next = !_isLandscape;
      await DesktopFullscreen.set(next);
      if (mounted) setState(() => _isLandscape = next);
      _keyFocus.requestFocus();
      return;
    }
    if (_isLandscape) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await AppOrientation.set([DeviceOrientation.portraitUp]);
      if (mounted) setState(() => _isLandscape = false);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await AppOrientation.set([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      if (mounted) setState(() => _isLandscape = true);
    }
  }

  void _scheduleHideControls() {
    _hideControlsTimer?.cancel();
    final item = _session.currentItem;
    if (item == null || item.isAudio) return;
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _session.isPlaying) {
        setState(() => _showControls = false);
        // El botón enfocado desaparece: el foco vuelve al reproductor para
        // que el mando siga funcionando.
        _keyFocus.requestFocus();
      }
    });
  }

  /// Teclas del mando de Google TV (y del teclado):
  /// - controles ocultos: OK/arriba/abajo los muestran (con el foco en
  ///   Play) e izquierda/derecha saltan 10 s;
  /// - controles visibles: las flechas mueven el foco entre botones;
  /// - Play/Pausa del mando y la barra espaciadora pausan siempre.
  KeyEventResult _onPlayerKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (DeviceChannel.isDesktop && event is KeyDownEvent) {
      // Teclado en escritorio: F o F11 alterna pantalla completa; Esc sale.
      if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) {
        _toggleLandscape();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape && _isLandscape) {
        _toggleLandscape();
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.mediaPause ||
        key == LogicalKeyboardKey.space) {
      _playPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaFastForward) {
      _session.seekRelative(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaRewind) {
      _session.seekRelative(-10);
      return KeyEventResult.handled;
    }
    if (_showControls) {
      // Cualquier tecla mantiene los controles a la vista; la navegación
      // entre botones la hace Flutter.
      _scheduleHideControls();
      if (!node.hasPrimaryFocus) return KeyEventResult.ignored;
      // Controles visibles pero ningún botón enfocado (p. ej. recién abierto
      // el reproductor): antes OK no hacía nada y la pausa fallaba "a veces".
      if (key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.gameButtonA) {
        _playPause();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        _session.seekRelative(-10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _session.seekRelative(10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        if (_playFocus.context != null) _playFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _session.seekRelative(-10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _session.seekRelative(10);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      setState(() => _showControls = true);
      _scheduleHideControls();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _playFocus.context != null) _playFocus.requestFocus();
      });
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) {
      _scheduleHideControls();
    }
  }

  void _playPause() {
    _session.playPause();
    if (_session.isPlaying) {
      _scheduleHideControls();
    } else {
      _hideControlsTimer?.cancel();
    }
  }

  /// Nombres en español de los códigos de idioma de las pistas.
  static const Map<String, String> _languageNames = {
    'es': 'Español',
    'spa': 'Español',
    'en': 'Inglés',
    'eng': 'Inglés',
    'ja': 'Japonés',
    'jpn': 'Japonés',
    'pt': 'Portugués',
    'por': 'Portugués',
    'fr': 'Francés',
    'fre': 'Francés',
    'fra': 'Francés',
    'it': 'Italiano',
    'ita': 'Italiano',
    'de': 'Alemán',
    'ger': 'Alemán',
    'deu': 'Alemán',
    'ko': 'Coreano',
    'kor': 'Coreano',
    'zh': 'Chino',
    'chi': 'Chino',
    'zho': 'Chino',
    'ru': 'Ruso',
    'rus': 'Ruso',
  };

  /// Nombre legible de una pista: su etiqueta ("Latino", "English") o el
  /// idioma, más los canales (5.1, estéreo).
  static String _trackName(VideoAudioTrack t, int index) {
    const names = _languageNames;
    // ExoPlayer pone a veces etiquetas genéricas ("Stereo", "Surround
    // 5.1") que no dicen el idioma: se ignoran.
    var label = t.label?.trim() ?? '';
    if (ActiveMediaSession.isGenericAudioLabel(label)) label = '';
    final lang = names[(t.language ?? '').toLowerCase().split('-').first];
    final base = label.isNotEmpty
        ? (lang != null && !label.toLowerCase().contains(lang.toLowerCase())
              ? '$label ($lang)'
              : label)
        : lang ?? 'Pista ${index + 1}';
    final ch = t.channelCount;
    final channels = ch == null
        ? ''
        : ch >= 6
        ? ' · 5.1'
        : ch == 2
        ? ' · Estéreo'
        : ch == 1
        ? ' · Mono'
        : '';
    return '$base$channels';
  }

  /// Nombre legible de unos subtítulos: título de la pista o idioma, con
  /// "(forzados)" si solo traducen carteles.
  static String _subtitleName(SubtitleTrack t, int index) {
    final lang =
        _languageNames[(t.language ?? '').toLowerCase().split('-').first];
    final title = t.title?.trim() ?? '';
    final base = title.isNotEmpty
        ? (lang != null && !title.toLowerCase().contains(lang.toLowerCase())
              ? '$title ($lang)'
              : title)
        : lang ?? 'Subtítulos ${index + 1}';
    final extra = <String>[
      if (t.isDefault == true) 'por defecto',
      if (RegExp(r'forced|forzad', caseSensitive: false).hasMatch(title))
        'solo carteles',
      if (RegExp(r'sdh|cc\b', caseSensitive: false).hasMatch(title))
        'para sordos',
      if ((t.codec ?? '').contains('pgs')) 'imagen',
    ];
    return extra.isEmpty ? base : '$base (${extra.join(', ')})';
  }

  /// Si hay nombres repetidos ("Inglés", "Inglés") los numera.
  static List<String> _uniqueNames(List<String> names) {
    final total = <String, int>{};
    for (final n in names) {
      total[n] = (total[n] ?? 0) + 1;
    }
    final seen = <String, int>{};
    return [
      for (final n in names)
        if ((total[n] ?? 0) > 1) '$n ${seen[n] = (seen[n] ?? 0) + 1}' else n,
    ];
  }

  /// Panel "Audio y subtítulos": idioma del audio (si hay más de uno) y
  /// subtítulos internos del archivo (o desactivarlos).
  Future<void> _pickTracks() async {
    final audio = _session.audioTracks;
    final subs = _session.subtitleTracks;
    final currentSub = _session.subtitleId;
    final audioNames = _uniqueNames([
      for (final (i, t) in audio.indexed) _trackName(t, i),
    ]);
    final subNames = _uniqueNames([
      for (final (i, t) in subs.indexed) _subtitleName(t, i),
    ]);
    Widget header(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
      child: Text(
        text.toUpperCase(),
        style: AppTextStyles.body(
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          color: AppColors.textMuted,
        ),
      ),
    );
    Widget option({
      required String label,
      required bool selected,
      required Object value,
      required BuildContext context,
    }) => ListTile(
      dense: true,
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_off,
        color: selected ? AppColors.accent : AppColors.textMuted,
        size: 20,
      ),
      title: Text(
        label,
        style: AppTextStyles.body(
          fontSize: 13.5,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      onTap: () => Navigator.of(context).pop(value),
    );

    final chosen = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadii.lg)),
      ),
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.75,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                child: Text(
                  'Audio y subtítulos',
                  style: Theme.of(context).textTheme.displaySmall,
                ),
              ),
              if (audio.length > 1) ...[
                header('Audio'),
                for (final (i, t) in audio.indexed)
                  option(
                    label: audioNames[i],
                    selected: t.isSelected,
                    value: t,
                    context: context,
                  ),
              ],
              if (subs.isNotEmpty) ...[
                // (nombres calculados abajo para distinguir repetidos)
                header('Subtítulos'),
                option(
                  label: 'Desactivados',
                  selected: currentSub == 'no',
                  value: 'off',
                  context: context,
                ),
                for (final (i, t) in subs.indexed)
                  option(
                    label: subNames[i],
                    selected: t.id == currentSub,
                    value: t,
                    context: context,
                  ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                child: Text(
                  'Se recordará para los próximos videos.',
                  style: AppTextStyles.body(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    switch (chosen) {
      case VideoAudioTrack t when !t.isSelected:
        await _session.selectAudioTrack(t);
      case SubtitleTrack t:
        await _session.selectSubtitle(t);
      case 'off':
        await _session.selectSubtitle(null);
    }
  }

  Future<void> _pickSpeed() async {
    const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
    final currentSpeed = _session.playbackSpeed;
    final chosen = await showModalBottomSheet<double>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadii.lg)),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  'Velocidad de reproducción',
                  style: Theme.of(context).textTheme.displaySmall,
                ),
              ),
              for (final s in speeds)
                ListTile(
                  leading: Icon(
                    s == currentSpeed
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: s == currentSpeed
                        ? AppColors.accent
                        : AppColors.textMuted,
                    size: 20,
                  ),
                  title: Text(
                    s == 1.0 ? 'Normal (1.0x)' : '${s}x',
                    style: AppTextStyles.body(
                      fontSize: 13.5,
                      fontWeight: s == currentSpeed
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                  ),
                  onTap: () => Navigator.of(context).pop(s),
                ),
            ],
          ),
        ),
      ),
    );
    if (chosen != null && mounted) {
      await _session.setPlaybackSpeed(chosen);
      _scheduleHideControls();
    }
  }

  String _formatDuration(Duration d) {
    final totalSeconds = d.inSeconds;
    if (totalSeconds <= 0) return '00:00';
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$mm:$ss';
    }
    return '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final item =
        _session.currentItem ??
        widget.playlist[widget.initialIndex.clamp(
          0,
          widget.playlist.length - 1,
        )];

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          ref.invalidate(continueWatchingProvider);
          ref.invalidate(planUsageProvider);
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          top: !_isLandscape,
          bottom: !_isLandscape,
          child: _session.useWebViewFallback
              ? _buildWebViewFallback(item)
              : Focus(
                  focusNode: _keyFocus,
                  autofocus: true,
                  onKeyEvent: _onPlayerKey,
                  child: PlayerGestures(
                    onTap: _toggleControls,
                    onFullscreen: DeviceChannel.isDesktop
                        ? _toggleLandscape
                        : null,
                    onSeek:
                        _session.controller?.value.isInitialized == true &&
                            !_session.loading
                        ? (seconds) {
                            _session.seekRelative(seconds);
                            _scheduleHideControls();
                          }
                        : null,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Center(child: _buildMediaSurface(item)),
                        if (_showControls ||
                            _session.loading ||
                            _session.block != null ||
                            _session.error != null)
                          _buildControlsOverlay(item),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildMediaSurface(PlayableMediaItem item) {
    if (_session.loading) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (item.artworkUrl.isNotEmpty || item.thumbnail != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.md),
              child: SizedBox(
                width: item.isAudio ? 160 : 120,
                height: item.isAudio ? 160 : 180,
                child: item.buildArtwork(iconSize: item.isAudio ? 56 : 44),
              ),
            ),
            const SizedBox(height: 20),
          ],
          const CircularProgressIndicator(color: AppColors.accent),
          const SizedBox(height: 14),
          Text(
            'Cargando reproducción…',
            style: AppTextStyles.body(fontSize: 13, color: Colors.white70),
          ),
        ],
      );
    }

    final block = _session.block;
    if (block != null) {
      return _PlaybackBlockedView(
        block: block,
        resetInSeconds: _session.resetInSeconds,
        isMusic: item.isAudio,
        onRetry: _session.initCurrentItem,
        onAction: () async {
          final router = ref.read(routerProvider);
          final nav = Navigator.of(context);
          await _session.stopAndClose();
          if (mounted) nav.maybePop();
          router.push(
            block == PlaybackBlock.auth ? Routes.login : '/cuenta/plan',
          );
        },
      );
    }

    if (_session.error != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, color: AppColors.danger, size: 44),
            const SizedBox(height: 12),
            Text(
              _session.error!,
              textAlign: TextAlign.center,
              style: AppTextStyles.body(fontSize: 13.5, color: Colors.white),
            ),
            if (_session.errorDetail != null) ...[
              const SizedBox(height: 8),
              SelectableText(
                _session.errorDetail!,
                textAlign: TextAlign.center,
                maxLines: 4,
                style: AppTextStyles.body(fontSize: 11, color: Colors.white38),
              ),
            ],
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: _session.initCurrentItem,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Reintentar'),
                ),
                ElevatedButton.icon(
                  onPressed: () => _session.setUseWebViewFallback(true),
                  icon: const Icon(Icons.play_circle_outline, size: 18),
                  label: const Text('Reproductor alternativo'),
                ),
                OutlinedButton.icon(
                  onPressed: () => DeviceChannel.openUrl(item.streamUrl),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('Abrir externo'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final ctrl = _session.controller;
    if (ctrl == null || !ctrl.value.isInitialized) {
      return const SizedBox.shrink();
    }

    if (item.isAudio) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.border),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.accent.withValues(alpha: 0.22),
                    blurRadius: 32,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: item.buildArtwork(iconSize: 72),
              ),
            ),
            const SizedBox(height: 24),
            Text(
              item.title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.body(
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (item.subtitle != null && item.subtitle!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                item.subtitle!,
                textAlign: TextAlign.center,
                style: AppTextStyles.body(
                  fontSize: 13.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
            // Deja libre la franja inferior donde van los controles para que
            // no tapen la carátula.
            const SizedBox(height: 150),
          ],
        ),
      );
    }

    final aspect = ctrl.value.aspectRatio > 0 ? ctrl.value.aspectRatio : 16 / 9;

    return AspectRatio(aspectRatio: aspect, child: VideoPlayer(ctrl));
  }

  Widget _buildQualityMenu(PlayableMediaItem item) {
    final files = _session.qualityFiles;
    bool selected(SameNameFile file) =>
        file.chatId == item.chatId && file.msgId == item.msgId;
    final active = files.where(selected).firstOrNull;
    return PopupMenuButton<SameNameFile>(
      tooltip: 'Cambiar calidad de reproducción',
      enabled:
          !_session.loading &&
          !_session.checkingQuality &&
          _session.controller?.value.isInitialized == true,
      position: PopupMenuPosition.under,
      color: AppColors.surfaceSecondary,
      onSelected: (file) {
        setState(() => _showControls = true);
        _session.changeQuality(file);
        _scheduleHideControls();
      },
      itemBuilder: (context) => [
        for (final file in files)
          PopupMenuItem(
            value: file,
            child: Text(
              [
                file.qualityLabel,
                formatFileSize(file.size),
              ].where((label) => label.isNotEmpty).join(' · '),
              style: TextStyle(
                color: selected(file) ? AppColors.accent : Colors.white,
                fontWeight: selected(file)
                    ? FontWeight.w700
                    : FontWeight.normal,
              ),
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(color: Colors.white30),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              active?.qualityLabel ?? 'Calidad',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 6),
            if (_session.checkingQuality)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              const Icon(
                Icons.keyboard_arrow_down,
                color: Colors.white,
                size: 18,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildControlsOverlay(PlayableMediaItem item) {
    final ctrl = _session.controller;
    final initialized =
        !_session.loading && ctrl != null && ctrl.value.isInitialized;
    final duration = initialized ? ctrl.value.duration : Duration.zero;
    final position = initialized ? ctrl.value.position : Duration.zero;
    final maxSeconds = duration.inMilliseconds / 1000.0;
    final currentSeconds =
        _draggingSeconds ??
        (position.inMilliseconds / 1000.0).clamp(
          0.0,
          maxSeconds > 0 ? maxSeconds : 1.0,
        );

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xCC000000),
            Color(0x33000000),
            Color(0x33000000),
            Color(0xDD000000),
          ],
          stops: [0.0, 0.25, 0.7, 1.0],
        ),
      ),
      child: Column(
        children: [
          // Barra superior
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
            child: Row(
              children: [
                IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  tooltip: 'Seguir en segundo plano',
                  icon: const Icon(
                    Icons.keyboard_arrow_down,
                    color: Colors.white,
                    size: 28,
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.body(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      if (item.subtitle != null && item.subtitle!.isNotEmpty)
                        Text(
                          item.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.body(
                            fontSize: 11.5,
                            color: Colors.white70,
                          ),
                        ),
                    ],
                  ),
                ),
                if (initialized &&
                    (_session.audioTracks.length > 1 ||
                        _session.subtitleTracks.isNotEmpty))
                  IconButton(
                    onPressed: _pickTracks,
                    tooltip: 'Audio y subtítulos',
                    icon: Icon(
                      _session.subtitleTracks.isNotEmpty
                          ? LucideIcons.captions
                          : LucideIcons.languages,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                if (initialized) ...[
                  TextButton(
                    onPressed: _pickSpeed,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      minimumSize: const Size(44, 36),
                    ),
                    child: Text(
                      '${_session.playbackSpeed}x',
                      style: AppTextStyles.mono(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _session.toggleMute,
                    icon: Icon(
                      _session.isMuted ? Icons.volume_off : Icons.volume_up,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ],
                if (!item.isAudio)
                  IconButton(
                    onPressed: _toggleLandscape,
                    tooltip: 'Rotar pantalla',
                    icon: Icon(
                      _isLandscape ? Icons.fullscreen_exit : Icons.fullscreen,
                      color: Colors.white,
                    ),
                  ),
                IconButton(
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    await _session.stopAndClose();
                    if (mounted) nav.maybePop();
                  },
                  tooltip: 'Detener y cerrar',
                  icon: const Icon(Icons.close, color: Colors.white, size: 22),
                ),
              ],
            ),
          ),

          if (_session.qualityFiles.length >= 2)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: _buildQualityMenu(item),
              ),
            ),
          const Spacer(),

          // Controles de reproducción
          if (initialized && _session.error == null)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_session.hasPrevious)
                  IconButton(
                    onPressed: () =>
                        _session.changeItem(_session.currentIndex - 1),
                    iconSize: 32,
                    color: Colors.white,
                    icon: const Icon(Icons.skip_previous),
                  ),
                const SizedBox(width: 8),
                GlassAction(
                  onPressed: () {
                    _session.seekRelative(-10);
                    _scheduleHideControls();
                  },
                  label: 'Retroceder 10 segundos',
                  child: const Icon(Icons.replay_10, size: 26),
                ),
                const SizedBox(width: 18),
                GlassAction(
                  focusNode: _playFocus,
                  label: ctrl.value.isPlaying ? 'Pausar' : 'Reproducir',
                  onPressed: _playPause,
                  diameter: 64,
                  accented: true,
                  blur: true,
                  child: ctrl.value.isBuffering
                      ? const SizedBox.square(
                          dimension: 28,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        )
                      : Icon(
                          ctrl.value.isPlaying ? Icons.pause : Icons.play_arrow,
                          color: Colors.white,
                          size: 36,
                        ),
                ),
                const SizedBox(width: 18),
                GlassAction(
                  onPressed: () {
                    _session.seekRelative(10);
                    _scheduleHideControls();
                  },
                  label: 'Avanzar 10 segundos',
                  child: const Icon(Icons.forward_10, size: 26),
                ),
                const SizedBox(width: 8),
                if (_session.hasNext)
                  IconButton(
                    onPressed: () =>
                        _session.changeItem(_session.currentIndex + 1),
                    iconSize: 32,
                    color: Colors.white,
                    icon: const Icon(Icons.skip_next),
                  ),
              ],
            ),

          // Los controles van pegados a la barra de progreso, abajo, en vez
          // de centrados encima del video o de la carátula.
          const SizedBox(height: 8),

          // Barra inferior con progreso y episodios/pistas
          if (initialized)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        _formatDuration(
                          Duration(seconds: currentSeconds.round()),
                        ),
                        style: AppTextStyles.mono(
                          fontSize: 11.5,
                          color: Colors.white,
                        ),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3.5,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6.5,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 14,
                            ),
                            activeTrackColor: AppColors.accent,
                            inactiveTrackColor: Colors.white24,
                            thumbColor: AppColors.accent,
                          ),
                          child: Slider(
                            value: currentSeconds,
                            min: 0.0,
                            max: maxSeconds > 0 ? maxSeconds : 1.0,
                            onChanged: (value) {
                              setState(() => _draggingSeconds = value);
                            },
                            onChangeEnd: (value) {
                              setState(() => _draggingSeconds = null);
                              _session.seekTo(
                                Duration(milliseconds: (value * 1000).round()),
                              );
                              _scheduleHideControls();
                            },
                          ),
                        ),
                      ),
                      Text(
                        _formatDuration(duration),
                        style: AppTextStyles.mono(
                          fontSize: 11.5,
                          color: Colors.white70,
                        ),
                      ),
                    ],
                  ),
                  if (_session.hasNext)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () =>
                            _session.changeItem(_session.currentIndex + 1),
                        icon: const Icon(
                          Icons.skip_next,
                          size: 18,
                          color: AppColors.accent,
                        ),
                        label: Text(
                          'Siguiente: ${_session.playlist[_session.currentIndex + 1].subtitle ?? _session.playlist[_session.currentIndex + 1].title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.body(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildWebViewFallback(PlayableMediaItem item) {
    final targetUrl = item.isBook ? item.readUrl : item.streamUrl;
    return Column(
      children: [
        Container(
          color: AppColors.surface,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            children: [
              IconButton(
                onPressed: () async {
                  final nav = Navigator.of(context);
                  await _session.stopAndClose();
                  if (mounted) nav.maybePop();
                },
                icon: const Icon(Icons.arrow_back, color: Colors.white),
              ),
              Expanded(
                child: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.body(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => DeviceChannel.openUrl(targetUrl),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Externo'),
              ),
            ],
          ),
        ),
        Expanded(
          child: defaultTargetPlatform == TargetPlatform.android
              ? AndroidView(
                  viewType: 'qvatube/webview',
                  creationParams: <String, dynamic>{'url': targetUrl},
                  creationParamsCodec: const StandardMessageCodec(),
                )
              : Center(
                  child: ElevatedButton.icon(
                    onPressed: () => DeviceChannel.openUrl(targetUrl),
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Abrir contenido'),
                  ),
                ),
        ),
      ],
    );
  }
}

/// Pantalla cuando el servidor rechaza la reproducción (límite del plan,
/// sesión caducada o servicio saturado), con la cuenta atrás del cupo.
class _PlaybackBlockedView extends StatefulWidget {
  const _PlaybackBlockedView({
    required this.block,
    required this.resetInSeconds,
    required this.isMusic,
    required this.onRetry,
    required this.onAction,
  });

  final PlaybackBlock block;
  final int resetInSeconds;
  final bool isMusic;
  final VoidCallback onRetry;
  final VoidCallback onAction;

  @override
  State<_PlaybackBlockedView> createState() => _PlaybackBlockedViewState();
}

class _PlaybackBlockedViewState extends State<_PlaybackBlockedView> {
  Timer? _timer;
  late int _remaining = widget.resetInSeconds;

  @override
  void initState() {
    super.initState();
    if (_remaining > 0) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_remaining <= 1) _timer?.cancel();
        setState(() => _remaining = (_remaining - 1).clamp(0, _remaining));
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _countdown(int total) {
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    return [h, m, s].map((n) => n.toString().padLeft(2, '0')).join(':');
  }

  @override
  Widget build(BuildContext context) {
    final (
      IconData icon,
      String title,
      String message,
      String? action,
    ) = switch (widget.block) {
      PlaybackBlock.limit => (
        Icons.lock_clock_outlined,
        'Límite alcanzado',
        'Alcanzaste el límite de reproducciones '
            '${widget.isMusic ? 'de música' : 'online'} de tu plan.\n'
            'Para aumentar tu límite, adquiere un plan.',
        'Ver planes',
      ),
      PlaybackBlock.auth => (
        Icons.person_outline,
        'Inicia sesión',
        'Tu sesión caducó. Inicia sesión de nuevo para reproducir online.',
        'Iniciar sesión',
      ),
      PlaybackBlock.busy => (
        Icons.cloud_off_outlined,
        'Servicio saturado',
        'El servicio de reproducción online está al máximo de su capacidad. '
            'Intenta de nuevo en unos segundos.',
        null,
      ),
    };

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: AppColors.accent, size: 44),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: AppTextStyles.body(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AppTextStyles.body(fontSize: 13.5, color: Colors.white70),
          ),
          if (widget.block == PlaybackBlock.limit &&
              widget.resetInSeconds > 0) ...[
            const SizedBox(height: 12),
            Text(
              'Se reinicia en ${_countdown(_remaining)}',
              style: AppTextStyles.body(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.accent,
              ),
            ),
          ],
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              if (action != null)
                ElevatedButton.icon(
                  onPressed: widget.onAction,
                  icon: Icon(
                    widget.block == PlaybackBlock.auth
                        ? Icons.login
                        : Icons.workspace_premium_outlined,
                    size: 18,
                  ),
                  label: Text(action),
                ),
              OutlinedButton.icon(
                onPressed: widget.onRetry,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Reintentar'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
