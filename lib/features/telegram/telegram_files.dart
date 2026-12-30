import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/platform/device_channel.dart';
import '../share/received_store.dart';
import 'legacy_downloads.dart';
import 'tdlib/td_client.dart';
import 'telegram_service.dart';

typedef DeliverySource = ({int chatId, int msgId});

enum DeliveryState {
  absent,
  waiting,
  available,
  downloading,
  downloaded,
  delayed,
}

/// Tipo de archivo que envió el bot.
enum TgFileKind { video, audio, document }

/// Datos del catálogo de un archivo que el bot envió con `delivery: "app"`
/// (`GET /api/telegram-files`).
@immutable
class TgCatalogInfo {
  const TgCatalogInfo({
    required this.title,
    this.poster,
    this.season,
    this.episode,
    this.categoryKey,
    this.chatId,
    this.msgId,
    this.artist,
    this.album,
  });

  factory TgCatalogInfo.fromJson(Map<String, dynamic> json) => TgCatalogInfo(
    title: json['title']?.toString() ?? '',
    poster: json['poster']?.toString(),
    season: (json['season'] as num?)?.toInt(),
    episode: (json['episode'] as num?)?.toInt(),
    categoryKey: json['category_key']?.toString(),
    chatId: (json['chat_id'] as num?)?.toInt(),
    msgId: (json['msg_id'] as num?)?.toInt(),
    artist: _text(json['artist']),
    album: _text(json['album']),
  );

  static String? _text(Object? v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  final String title;

  /// Música: intérprete y álbum del catálogo (para agrupar por álbum).
  final String? artist;
  final String? album;

  /// Ruta del servidor (`/cover/…`) o URL de TMDb.
  final String? poster;
  final int? season;
  final int? episode;
  final String? categoryKey;

  /// Contenido del catálogo de origen (`chat_id` / `msg_id`): sirve para
  /// saber si algo ya se pidió al gestor y no pedirlo dos veces.
  final int? chatId;
  final int? msgId;

  /// "T1 · E07" para episodios; vacío si no aplica.
  String get episodeLabel {
    final s = season, e = episode;
    if (s == null || e == null) return '';
    return 'T$s · E${e.toString().padLeft(2, '0')}';
  }
}

/// Archivo que el bot de QvaTube envió al chat del usuario.
class TgFile {
  TgFile({
    required this.messageId,
    required this.fileId,
    required this.name,
    required this.kind,
    required this.date,
    this.caption = '',
    this.thumbnail,
    this.durationSeconds = 0,
    this.performer,
    this.trackTitle,
    this.coverFileId,
  });

  final int messageId;
  final int fileId;
  final String name;
  final TgFileKind kind;
  final DateTime date;
  final String caption;

  /// Miniatura muy pequeña (JPEG) que viene dentro del propio mensaje.
  final Uint8List? thumbnail;
  final int durationSeconds;

  /// Audio: intérprete y título de la pista según Telegram (etiquetas ID3).
  final String? performer;
  final String? trackTitle;

  /// Archivo de TDLib con la carátula del disco / miniatura en buena
  /// calidad (se baja bajo demanda, ver [TelegramFiles.coverOf]).
  final int? coverFileId;

  /// Ruta local de la carátula ya descargada de Telegram.
  String? coverPath;

  /// Título, carátula y episodio del catálogo, si el archivo llegó por el
  /// gestor de descargas (si no, solo se conoce el nombre del archivo).
  TgCatalogInfo? catalog;

  /// Nombre para mostrar: el del catálogo o, si no hay, el del archivo.
  String get title {
    final c = catalog;
    if (c == null || c.title.isEmpty) return name;
    final ep = c.episodeLabel;
    return ep.isEmpty ? c.title : '${c.title} · $ep';
  }

  int size = 0;
  int downloaded = 0;
  bool downloading = false;
  bool completed = false;
  String localPath = '';

  double get progress => size > 0 ? (downloaded / size).clamp(0, 1) : 0;

  /// Se puede ver en el reproductor de QvaTube.
  bool get playable => kind != TgFileKind.document || _looksLikeVideo(name);

  /// Libro que se puede abrir en el lector de QvaTube (EPUB o PDF).
  bool get readable =>
      RegExp(r'\.(epub|pdf)$', caseSensitive: false).hasMatch(name);

  static bool _looksLikeVideo(String name) => RegExp(
    r'\.(mp4|mkv|avi|mov|webm|m4v|ts|mp3|m4a|flac|ogg|opus|wav)$',
    caseSensitive: false,
  ).hasMatch(name);

  /// Aplica el estado de un objeto `file` de TDLib.
  void applyFile(Map<String, dynamic> file) {
    final local = (file['local'] as Map?) ?? const {};
    size = _int(file['size']) > 0
        ? _int(file['size'])
        : _int(file['expected_size']);
    downloaded = _int(local['downloaded_size']);
    downloading = local['is_downloading_active'] == true;
    completed = local['is_downloading_completed'] == true;
    localPath = local['path']?.toString() ?? '';
    if (completed && localPath.isNotEmpty) {
      LegacyDownloads.remember(messageId, localPath);
    } else if (!completed && !downloading && downloaded == 0) {
      // Descargado antes en la otra ubicación (interna o SD): TDLib ya no
      // lo encuentra, pero el archivo sigue ahí y se puede ver.
      final old = LegacyDownloads.find(messageId, name, size);
      if (old != null) {
        completed = true;
        downloaded = size;
        localPath = old;
      }
    }
  }

  static int _int(Object? v) => v is num ? v.toInt() : 0;
}

/// Lista de archivos del bot y descargas desde Telegram (TDLib), con
/// progreso, pausa y reanudación. Las descargas siguen con la app cerrada
/// gracias al servicio en primer plano de Android.
class TelegramFiles extends ChangeNotifier {
  TelegramFiles._() {
    // Lo recibido por Wi-Fi aparece en el gestor junto a lo del bot.
    ReceivedStore.instance.addListener(notifyListeners);
    unawaited(_hiddenLoaded);
  }

  // ── Quitados del gestor ───────────────────────────────────────────────

  static const String _hiddenKey = 'qvatube.telegram_hidden';

  /// Mensajes del chat del bot que el usuario quitó del gestor (siguen en
  /// Telegram; solo dejan de verse aquí).
  final Set<int> _hidden = {};
  late final Future<void> _hiddenLoaded = _loadHidden();

  List<TgFile> get hiddenFiles =>
      _files.where((file) => _hidden.contains(file.messageId)).toList();

  Future<void> _loadHidden() async {
    final prefs = await SharedPreferences.getInstance();
    _hidden.addAll(
      (prefs.getStringList(_hiddenKey) ?? const [])
          .map(int.tryParse)
          .whereType<int>(),
    );
    if (_hidden.isNotEmpty) notifyListeners();
  }

  Future<void> _saveHidden() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_hiddenKey, [for (final id in _hidden) '$id']);
  }

  /// Quita archivos del gestor. Lo descargado se borra del teléfono; lo
  /// recibido por Wi-Fi se borra del todo (no está en el chat del bot).
  Future<void> hide(Iterable<TgFile> files) async {
    await _hiddenLoaded;
    for (final f in files.toList()) {
      if (f.fileId < 0) {
        await ReceivedStore.instance.delete(f);
        continue;
      }
      if (f.downloading) await pause(f);
      if (f.downloaded > 0 || f.completed) await remove(f);
      _hidden.add(f.messageId);
    }
    await _saveHidden();
    notifyListeners();
  }

  /// Deshace [hide] (solo lo del bot; lo borrado del teléfono se puede
  /// volver a descargar).
  Future<void> unhide(Iterable<TgFile> files) async {
    await _hiddenLoaded;
    var changed = false;
    for (final f in files) {
      if (_hidden.remove(f.messageId)) changed = true;
    }
    if (!changed) return;
    await _saveHidden();
    notifyListeners();
  }

  static final TelegramFiles instance = TelegramFiles._();

  /// Mensajes del chat del bot que se revisan como máximo. Con 400 se
  /// perdían los archivos más antiguos de quien usa mucho el bot (el bot
  /// también manda textos, así que hay más mensajes que archivos).
  static const int _maxMessages = 5000;

  final List<TgFile> _files = [];
  final Map<int, TgFile> _byFileId = {};
  StreamSubscription<Map<String, dynamic>>? _sub;
  TdClient? _listening;
  bool _loading = false;
  String? _error;
  int? _botChatId;

  List<TgFile> get files => List.unmodifiable([
    for (final f in _files)
      if (!_hidden.contains(f.messageId)) f,
    ...ReceivedStore.instance.asTgFiles,
  ]);
  bool get loading => _loading;
  String? get error => _error;

  TdClient? get _client => TelegramService.instance.client;

  void _listen() {
    final client = _client;
    if (client == null || identical(client, _listening)) return;
    _sub?.cancel();
    _listening = client;
    _sub = client.updates.listen((update) {
      if (update['@type'] == 'updateFile') {
        _onFile(update['file'] as Map<String, dynamic>);
      } else if (update['@type'] == 'updateNewMessage') {
        final message = update['message'] as Map<String, dynamic>?;
        if (message != null &&
            _botChatId != null &&
            message['chat_id'] == _botChatId &&
            message['is_outgoing'] != true) {
          final file = parseMessage(message);
          if (file != null) mergeIncoming([file]);
        }
      }
    });
    // La notificación cambia de "Esperando conexión" a "Descargando" al
    // conectar (y al revés si se cae la red).
    TelegramService.instance.online
      ..removeListener(_syncNotification)
      ..addListener(_syncNotification);
  }

  /// Al abrir la app: en cuanto la sesión de Telegram esté lista, lee la
  /// lista (primero la copia del teléfono) y retoma las descargas que
  /// estaban en marcha, sin esperar a que el usuario abra Cuenta →
  /// Telegram.
  void preloadInBackground(
    Future<String> Function() botUsername, {
    Future<List<Map<String, dynamic>>> Function()? catalog,
  }) {
    final tg = TelegramService.instance;
    Future<void> start() async {
      if (_files.isNotEmpty || _loading) return;
      final rows = catalog;
      if (rows != null) {
        unawaited(rows().then(applyCatalog).catchError((_) {}));
      }
      await loadLibrary(botUsername);
    }

    if (tg.isReady) {
      unawaited(start());
      return;
    }
    void listener() {
      if (!tg.isReady) return;
      tg.removeListener(listener);
      unawaited(start());
    }

    tg.addListener(listener);
  }

  /// Id del chat del bot guardado en el teléfono: al abrir la app TDLib
  /// puede tardar minutos en conectar y `searchPublicChat` necesita red.
  static const String _botChatKey = 'qvatube.telegram_bot_chat';

  bool _syncing = false;

  /// Filas de `GET /api/telegram-files`: (tamaño, hora de envío, datos).
  final List<({int size, DateTime? sentAt, TgCatalogInfo info})> _catalog = [];

  /// Pistas de `GET /api/category-tracks?cat=music`: permite recuperar la
  /// portada (`/cover/{chat}/{msg}`), el artista y el álbum de canciones que
  /// llegaron al chat del bot antes del gestor de descargas o por deep-link.
  final Map<int, List<TgCatalogInfo>> _musicBySize = {};
  final Map<String, TgCatalogInfo> _musicByTitle = {};
  final Map<String, TgCatalogInfo> _musicById = {};

  /// Aplica la lista de `GET /api/telegram-files` (título, carátula y
  /// temporada/episodio de lo que el bot envió con el gestor de descargas).
  void applyCatalog(List<Map<String, dynamic>> rows) {
    // La primera lectura tras autorizar puede no incluir el envío todavía.
    final latest = rows.map(_row).toList();
    final known = latest
        .map((r) => (chatId: r.info.chatId, msgId: r.info.msgId))
        .toSet();
    _catalog.removeWhere((r) {
      final source = (chatId: r.info.chatId, msgId: r.info.msgId);
      return !_pending.contains(source) || known.contains(source);
    });
    _catalog.insertAll(0, latest);
    _matchCatalog(_files);
    notifyListeners();
  }

  /// Aplica las pistas de `GET /api/category-tracks?cat=music` para completar
  /// portada, artista y álbum de la música en el gestor.
  void applyMusicCatalog(List<Map<String, dynamic>> tracks) {
    _musicBySize.clear();
    _musicByTitle.clear();
    _musicById.clear();
    for (final t in tracks) {
      final chatId = (t['chat_id'] as num?)?.toInt();
      final msgId = (t['msg_id'] as num?)?.toInt();
      if (chatId == null || msgId == null) continue;
      final title = t['title']?.toString().trim() ?? '';
      final artist = _tag(t['artist']);
      final album = _tag(t['album']);
      final size = (t['size'] as num?)?.toInt() ?? 0;
      final info = TgCatalogInfo(
        title: title,
        poster: '/cover/$chatId/$msgId',
        categoryKey: 'music',
        chatId: chatId,
        msgId: msgId,
        artist: artist,
        album: album,
      );
      _musicById['$chatId:$msgId'] = info;
      if (size > 0) {
        _musicBySize.putIfAbsent(size, () => []).add(info);
      }
      final key = _normKey(title);
      if (key.isNotEmpty) {
        _musicByTitle.putIfAbsent(key, () => info);
        if (artist != null) {
          _musicByTitle.putIfAbsent('${_normKey(artist)}|$key', () => info);
        }
      }
    }
    _matchCatalog(_files);
    notifyListeners();
  }

  static String _normKey(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'\.[^.]+$'), '')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  static ({int size, DateTime? sentAt, TgCatalogInfo info}) _row(
    Map<String, dynamic> row,
  ) => (
    size: (row['size'] as num?)?.toInt() ?? 0,
    sentAt: _sentAt(row['sent_at']),
    info: TgCatalogInfo.fromJson(row),
  );

  static DateTime? _sentAt(Object? value) {
    final raw = value?.toString().trim() ?? '';
    if (raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    return parsed?.isUtc == false ? DateTime.tryParse('${raw}Z') : parsed;
  }

  // El registro de envíos solo aporta metadatos. La confirmación requiere
  // encontrar el mensaje en TDLib y que sea visible en la biblioteca.
  final _pending = <DeliverySource>{};
  final _delayed = <DeliverySource>{};
  int _session = 0;
  int get session => _session;
  Future<void>? _refreshing;
  int get waitingCount => _pending.where((s) => visibleFile(s) == null).length;

  TgFile? visibleFile(DeliverySource source) {
    final file = fileFor(source.chatId, source.msgId);
    return file == null || _hidden.contains(file.messageId) ? null : file;
  }

  DeliveryState statusFor(DeliverySource source) {
    final file = visibleFile(source);
    if (file != null) {
      if (file.completed) return DeliveryState.downloaded;
      if (file.downloading) return DeliveryState.downloading;
      return DeliveryState.available;
    }
    if (_pending.contains(source)) return DeliveryState.waiting;
    return _delayed.contains(source)
        ? DeliveryState.delayed
        : DeliveryState.absent;
  }

  bool beginDelivery(Iterable<DeliverySource> sources) {
    if (sources.any(_pending.contains)) return false;
    _pending.addAll(sources);
    _delayed.removeAll(sources);
    notifyListeners();
    return true;
  }

  void finishDelivery(
    Iterable<DeliverySource> sources, {
    bool delayed = false,
  }) {
    _pending.removeAll(sources);
    if (delayed) _delayed.addAll(sources.where((s) => visibleFile(s) == null));
    notifyListeners();
  }

  Future<List<DeliverySource>> missingAfterRestore(
    Iterable<DeliverySource> sources,
  ) async {
    await unhide(
      [for (final s in sources) fileFor(s.chatId, s.msgId)].whereType<TgFile>(),
    );
    return sources.where((s) => visibleFile(s) == null).toList();
  }

  // Sigue comprobando el pedido aunque se cierre la ficha. Una vez recibido
  // un archivo, no deshacer si el usuario decide ocultarlo durante el lote.
  Future<bool> waitForDelivery(
    List<DeliverySource> missing,
    Future<List<Map<String, dynamic>>> Function() catalog,
  ) async {
    final generation = _session;
    final timer = Stopwatch()..start();
    while (generation == _session &&
        timer.elapsed < const Duration(minutes: 3)) {
      try {
        await refreshDeliveries(catalog).timeout(const Duration(seconds: 12));
      } catch (_) {
        // Un fallo temporal de red no debe provocar otra autorización.
      }
      if (generation != _session) return false;
      missing = await missingAfterRestore(missing);
      if (missing.isEmpty) return true;
      await Future<void>.delayed(const Duration(seconds: 4));
    }
    return false;
  }

  void addCatalogRow(Map<String, dynamic> row) {
    _catalog.insert(0, _row(row));
    _matchCatalog(_files);
    notifyListeners();
  }

  // Todos los pedidos simultáneos comparten una lectura corta del chat.
  Future<void> refreshDeliveries(
    Future<List<Map<String, dynamic>>> Function() catalog,
  ) {
    final current = _refreshing;
    if (current != null) return current;
    final generation = _session;
    final next =
        Future.wait([
          _readLatest(generation),
          catalog().then((rows) {
            if (generation == _session && rows.isNotEmpty) applyCatalog(rows);
          }),
        ]).then<void>((_) {}).whenComplete(() {
          if (generation == _session) _refreshing = null;
        });
    return _refreshing = next;
  }

  Future<void> _readLatest(int generation) async {
    final client = _client;
    if (client == null || !TelegramService.instance.online.value) return;
    _listen();
    final chat =
        _botChatId ?? await _findBotChat(client, _botUsername ?? 'qvatube_bot');
    if (chat == null || generation != _session) return;
    _botChatId = chat;
    final page = await client.send({
      '@type': 'getChatHistory',
      'chat_id': chat,
      'from_message_id': 0,
      'offset': 0,
      'limit': 100,
      'only_local': false,
    }, timeout: const Duration(seconds: 12));
    if (generation != _session) return;
    final messages = (page['messages'] as List?) ?? const [];
    mergeIncoming(
      messages
          .whereType<Map<String, dynamic>>()
          .where((m) => m['is_outgoing'] != true)
          .map(parseMessage)
          .whereType<TgFile>(),
    );
  }

  void mergeIncoming(Iterable<TgFile> incoming) {
    final added = <TgFile>[];
    for (final f in incoming) {
      final previous = _byFileId[f.fileId];
      if (previous != null && previous.messageId >= f.messageId) continue;
      if (previous != null) {
        _files.remove(previous);
        added.remove(previous);
      }
      _byFileId[f.fileId] = f;
      added.add(f);
    }
    if (added.isEmpty) return;
    _matchCatalog(added);
    _files.insertAll(0, added);
    _files.sort((a, b) => b.messageId.compareTo(a.messageId));
    notifyListeners();
  }

  /// Archivo del chat que corresponde a ese contenido del catálogo, si ya
  /// llegó y está en la lista.
  TgFile? fileFor(int chatId, int msgId) {
    for (final f in _files) {
      final c = f.catalog;
      if (c?.chatId == chatId && c?.msgId == msgId) return f;
    }
    return null;
  }

  /// Une cada archivo del chat con su fila del servidor.
  ///
  /// No se puede usar el `telegram_message_id` del servidor: en los chats
  /// privados cada cuenta numera los mensajes por su lado (el bot ve un id
  /// y el usuario otro). Se cruza por el tamaño exacto del archivo y, si
  /// hay varios iguales, por la hora de envío más cercana.
  void _matchCatalog(List<TgFile> files) {
    for (final f in files) {
      f.catalog = null;
      if (f.size <= 0) continue;
      Duration? best;
      for (final row in _catalog) {
        if (row.size != f.size) continue;
        final sent = row.sentAt;
        final gap = sent == null
            ? const Duration(days: 1)
            : f.date.difference(sent).abs();
        if (gap > const Duration(days: 2)) continue;
        if (best == null || gap < best) {
          best = gap;
          f.catalog = row.info;
        }
      }
      if (f.kind == TgFileKind.audio) {
        final c = f.catalog;
        if (c == null) {
          f.catalog = _findMusicCatalog(f);
        } else if (c.artist == null ||
            c.album == null ||
            (c.poster ?? '').isEmpty) {
          final m = (c.chatId != null && c.msgId != null)
              ? _musicById['${c.chatId}:${c.msgId}']
              : _findMusicCatalog(f);
          if (m != null) {
            f.catalog = TgCatalogInfo(
              title: c.title.isNotEmpty ? c.title : m.title,
              poster: (c.poster ?? '').isNotEmpty ? c.poster : m.poster,
              season: c.season,
              episode: c.episode,
              categoryKey: c.categoryKey ?? 'music',
              chatId: c.chatId ?? m.chatId,
              msgId: c.msgId ?? m.msgId,
              artist: c.artist ?? m.artist,
              album: c.album ?? m.album,
            );
          }
        }
      }
    }
  }

  TgCatalogInfo? _findMusicCatalog(TgFile f) {
    if (_musicBySize.isEmpty && _musicByTitle.isEmpty) return null;
    final bySize = _musicBySize[f.size];
    if (bySize != null && bySize.isNotEmpty) {
      if (bySize.length == 1) return bySize.first;
      final wanted = _normKey(f.trackTitle ?? f.name);
      for (final m in bySize) {
        if (_normKey(m.title) == wanted) return m;
      }
      return bySize.first;
    }
    final titleKey = _normKey(f.trackTitle ?? f.name);
    if (titleKey.isEmpty) return null;
    final artist = f.performer;
    if (artist != null && artist.isNotEmpty) {
      final exact = _musicByTitle['${_normKey(artist)}|$titleKey'];
      if (exact != null) return exact;
    }
    return _musicByTitle[titleKey];
  }

  String? _botUsername;
  VoidCallback? _onlineListener;

  /// Actualizando la lista desde los servidores de Telegram.
  bool get syncing => _syncing;

  /// Progreso conjunto de las descargas en marcha (para el aro del botón
  /// de descargas de la barra superior); `count == 0` si no hay ninguna.
  ({int count, int done, int total}) get activeProgress {
    var count = 0, done = 0, total = 0;
    for (final f in _files) {
      if (!f.downloading || f.completed) continue;
      count++;
      done += f.downloaded;
      total += f.size;
    }
    return (count: count, done: done, total: total);
  }

  /// Sin nada guardado en el teléfono y esperando a que Telegram conecte.
  bool get waitingForConnection {
    final telegram = TelegramService.instance;
    return telegram.isReady &&
        _files.isEmpty &&
        !_loading &&
        _error == null &&
        !telegram.online.value;
  }

  /// Con el identificador local del chat basta para consultar TDLib.
  Future<void> loadLibrary(Future<String> Function() botUsername) async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.containsKey(_botChatKey)
        ? _botUsername ?? 'qvatube_bot'
        : await botUsername().timeout(
            const Duration(seconds: 2),
            onTimeout: () => 'qvatube_bot',
          );
    await load(name);
  }

  /// Lee el chat del bot [botUsername] y arma la lista de archivos.
  ///
  /// Primero con lo que TDLib tiene guardado en el teléfono (inmediato y
  /// sin conexión) y después, en cuanto Telegram esté conectado, con lo
  /// del servidor.
  Future<void> load(String botUsername) async {
    final client = _client;
    if (client == null || _loading) return;
    final generation = _session;
    _botUsername = botUsername.replaceFirst('@', '');
    _listen();
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final chatId = await _findBotChat(client, _botUsername!);
      if (generation != _session) return;
      if (chatId != null) {
        _botChatId = chatId;
        // Abrir el chat hace que TDLib traiga los mensajes del servidor.
        client.sendRaw({'@type': 'openChat', 'chat_id': chatId});
        final local = await _scan(client, chatId, onlyLocal: true);
        if (generation != _session) return;
        mergeIncoming(local);
        unawaited(_resumePending());
      }
    } catch (_) {
      // Sin copia local: se intenta otra vez con conexión.
    } finally {
      _loading = false;
      notifyListeners();
    }
    _syncWhenOnline();
  }

  /// Chat del bot: el guardado, el que TDLib ya conoce (sin red) o, como
  /// último recurso, la búsqueda en el servidor.
  Future<int?> _findBotChat(TdClient client, String username) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt(_botChatKey);
    if (saved != null) return saved;

    int? found;
    try {
      final local = await client.send({
        '@type': 'searchChats',
        'query': username,
        'limit': 5,
      }, timeout: const Duration(seconds: 10));
      for (final id in ((local['chat_ids'] as List?) ?? const []).cast<num>()) {
        if (await _isBotChat(client, id.toInt(), username)) {
          found = id.toInt();
          break;
        }
      }
    } catch (_) {}
    if (found == null && TelegramService.instance.online.value) {
      final chat = await client.send({
        '@type': 'searchPublicChat',
        'username': username,
      }, timeout: const Duration(seconds: 30));
      found = (chat['id'] as num).toInt();
    }
    if (found != null) await prefs.setInt(_botChatKey, found);
    return found;
  }

  Future<bool> _isBotChat(TdClient client, int chatId, String username) async {
    final chat = await client.send({
      '@type': 'getChat',
      'chat_id': chatId,
    }, timeout: const Duration(seconds: 10));
    final type = chat['type'] as Map?;
    if (type?['@type'] != 'chatTypePrivate') return false;
    final user = await client.send({
      '@type': 'getUser',
      'user_id': type!['user_id'],
    }, timeout: const Duration(seconds: 10));
    final names = ((user['usernames'] as Map?)?['active_usernames'] as List?)
        ?.map((n) => n.toString().toLowerCase());
    return names?.contains(username.toLowerCase()) ?? false;
  }

  /// Recorre el historial del chat del bot y devuelve sus archivos.
  Future<List<TgFile>> _scan(
    TdClient client,
    int chatId, {
    required bool onlyLocal,
  }) async {
    final found = <TgFile>[];
    final seenIds = <int>{};
    // Si el mismo archivo se pidió varias veces, el chat lo tiene repetido
    // y TDLib usa el mismo file_id para todas las copias: se muestra una
    // sola (la más reciente; el historial llega de nuevo a viejo).
    final seenFiles = <int>{};
    var fromId = 0;
    var emptyRounds = 0;
    // Con el servidor, TDLib a veces devuelve solo el mensaje frontera
    // mientras trae la página siguiente: se insiste antes de dar el
    // historial por terminado.
    final maxEmpty = onlyLocal ? 2 : 4;
    while (seenIds.length < _maxMessages && emptyRounds < maxEmpty) {
      if (emptyRounds > 0 && !onlyLocal) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      final page = await client.send({
        '@type': 'getChatHistory',
        'chat_id': chatId,
        'from_message_id': fromId,
        'offset': 0,
        'limit': 100,
        'only_local': onlyLocal,
      }, timeout: Duration(seconds: onlyLocal ? 10 : 30));
      final messages = (page['messages'] as List?) ?? const [];
      if (messages.isEmpty) {
        emptyRounds++;
        continue;
      }
      var nuevos = 0;
      for (final m in messages.cast<Map<String, dynamic>>()) {
        final id = (m['id'] as num).toInt();
        fromId = id;
        // El mensaje frontera entre páginas puede repetirse.
        if (!seenIds.add(id)) continue;
        nuevos++;
        if (m['is_outgoing'] == true) continue;
        final file = parseMessage(m);
        if (file != null && seenFiles.add(file.fileId)) found.add(file);
      }
      emptyRounds = nuevos == 0 ? emptyRounds + 1 : 0;
    }
    return found;
  }

  void _replace(List<TgFile> found, int newest) {
    // Un envío puede llegar mientras se recorren las páginas del historial.
    if (_files.isNotEmpty) {
      final arrivals = _files.where((f) => f.messageId > newest).toList();
      final ids = arrivals.map((f) => f.fileId).toSet();
      found = [...arrivals, ...found.where((f) => !ids.contains(f.fileId))];
    }
    _matchCatalog(found);
    _files
      ..clear()
      ..addAll(found);
    _byFileId
      ..clear()
      ..addEntries(found.map((f) => MapEntry(f.fileId, f)));
    unawaited(_resumePending());
  }

  /// Descargas que el usuario dejó en marcha (TDLib no las recuerda al
  /// cerrar la app). Se guardan por file_id, que TDLib mantiene entre
  /// sesiones gracias a su base de datos de archivos.
  static const String _activeKey = 'qvatube.telegram_active_downloads';

  Future<Set<int>> _activeIds() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_activeKey) ?? const [])
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
  }

  Future<void> _setActive(int fileId, bool active) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = await _activeIds();
    final changed = active ? ids.add(fileId) : ids.remove(fileId);
    if (changed) {
      await prefs.setStringList(_activeKey, [for (final id in ids) '$id']);
    }
  }

  /// Al abrir la app vuelve a poner en cola las descargas que estaban en
  /// marcha: arrancan solas en cuanto Telegram conecta, sin tocar nada.
  Future<void> _resumePending() async {
    await _hiddenLoaded;
    final ids = await _activeIds();
    if (ids.isEmpty) return;
    for (final id in ids) {
      final f = _byFileId[id];
      if (f == null) continue;
      if (f.completed || _hidden.contains(f.messageId)) {
        await _setActive(id, false);
      } else if (!f.downloading) {
        await download(f);
      }
    }
  }

  /// Actualiza desde el servidor ya, o en cuanto Telegram conecte.
  void _syncWhenOnline() {
    final online = TelegramService.instance.online;
    if (online.value) {
      unawaited(_syncFromServer());
      return;
    }
    if (_onlineListener != null) return;
    void listener() {
      if (!online.value) return;
      online.removeListener(listener);
      _onlineListener = null;
      unawaited(_syncFromServer());
    }

    _onlineListener = listener;
    online.addListener(listener);
  }

  Future<void> _syncFromServer() async {
    final client = _client;
    if (client == null || _syncing || _loading) return;
    final generation = _session;
    var chatId = _botChatId;
    _syncing = true;
    notifyListeners();
    try {
      if (chatId == null) {
        final username = _botUsername;
        if (username == null) return;
        chatId = await _findBotChat(client, username);
        if (generation != _session || chatId == null) return;
        _botChatId = chatId;
        client.sendRaw({'@type': 'openChat', 'chat_id': chatId});
      }
      final newest = _files.firstOrNull?.messageId ?? 0;
      final found = await _scan(client, chatId, onlyLocal: false);
      if (generation != _session) return;
      _replace(found, newest);
      _error = null;
    } catch (e) {
      if (_files.isEmpty) {
        _error = e is TdError
            ? 'No se pudo leer el chat del bot (${e.message}).'
            : 'No se pudo leer el chat del bot. Revisa tu conexión.';
      }
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// Convierte un mensaje con archivo en [TgFile] (o `null` si no tiene).
  @visibleForTesting
  static TgFile? parseMessage(Map<String, dynamic> message) {
    final content = (message['content'] as Map?)?.cast<String, dynamic>();
    if (content == null) return null;
    final date = DateTime.fromMillisecondsSinceEpoch(
      ((message['date'] as num?)?.toInt() ?? 0) * 1000,
    );
    final caption = ((content['caption'] as Map?)?['text'] ?? '').toString();

    Map<String, dynamic>? media;
    Map<String, dynamic>? file;
    TgFileKind kind;
    switch (content['@type']) {
      case 'messageVideo':
        media = (content['video'] as Map).cast<String, dynamic>();
        file = (media['video'] as Map).cast<String, dynamic>();
        kind = TgFileKind.video;
      case 'messageAudio':
        media = (content['audio'] as Map).cast<String, dynamic>();
        file = (media['audio'] as Map).cast<String, dynamic>();
        kind = TgFileKind.audio;
      case 'messageDocument':
        media = (content['document'] as Map).cast<String, dynamic>();
        file = (media['document'] as Map).cast<String, dynamic>();
        kind = TgFileKind.document;
      default:
        return null;
    }

    final mini =
        (media['minithumbnail'] ?? media['album_cover_minithumbnail']) as Map?;
    Uint8List? thumb;
    final data = mini?['data'];
    if (data is String && data.isNotEmpty) {
      try {
        thumb = base64Decode(data);
      } catch (_) {}
    }
    var name = media['file_name']?.toString() ?? '';
    if (name.isEmpty) name = media['title']?.toString() ?? '';
    if (name.isEmpty && caption.isNotEmpty) name = caption.split('\n').first;
    if (name.isEmpty) name = 'Archivo ${message['id']}';

    final tg =
        TgFile(
            messageId: (message['id'] as num).toInt(),
            fileId: (file['id'] as num).toInt(),
            name: name,
            kind: kind,
            date: date,
            caption: caption,
            thumbnail: thumb,
            durationSeconds: (media['duration'] as num?)?.toInt() ?? 0,
            performer: kind == TgFileKind.audio
                ? _tag(media['performer'])
                : null,
            trackTitle: kind == TgFileKind.audio ? _tag(media['title']) : null,
            coverFileId: _coverId(media),
          )
          ..coverPath = _coverPath(media)
          ..applyFile(file);
    return tg;
  }

  /// Id del archivo de carátula: la del disco en audio, la miniatura en
  /// video y documentos.
  static int? _coverId(Map<String, dynamic> media) {
    final thumb =
        (media['album_cover_thumbnail'] ?? media['thumbnail']) as Map?;
    final id = (thumb?['file'] as Map?)?['id'];
    return id is num ? id.toInt() : null;
  }

  static String? _coverPath(Map<String, dynamic> media) {
    final thumb =
        (media['album_cover_thumbnail'] ?? media['thumbnail']) as Map?;
    final local = (thumb?['file'] as Map?)?['local'] as Map?;
    if (local?['is_downloading_completed'] != true) return null;
    return _tag(local?['path']);
  }

  static String? _tag(Object? v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  final Set<int> _coversInFlight = {};

  /// Ruta local de la carátula de [f] que trae el mensaje de Telegram
  /// (carátula del disco en audio, miniatura en video). La baja la primera
  /// vez (es pequeña) y la recuerda; `null` si no tiene o no hay conexión.
  Future<String?> coverOf(TgFile f) async {
    final cached = f.coverPath;
    if (cached != null && cached.isNotEmpty) return cached;
    if (!TelegramService.instance.online.value) return null;
    final id = f.coverFileId, client = _client;
    if (id == null || client == null || !_coversInFlight.add(id)) return null;
    try {
      final res = await client
          .send({
            '@type': 'downloadFile',
            'file_id': id,
            'priority': 1,
            'offset': 0,
            'limit': 0,
            'synchronous': true,
          })
          .timeout(const Duration(seconds: 8));
      final local = (res['local'] as Map?) ?? const {};
      if (local['is_downloading_completed'] == true) {
        final path = local['path']?.toString() ?? '';
        if (path.isNotEmpty) {
          f.coverPath = path;
          notifyListeners();
        }
      }
    } catch (_) {
    } finally {
      _coversInFlight.remove(id);
    }
    return f.coverPath;
  }

  void _onFile(Map<String, dynamic> file) {
    final id = (file['id'] as num?)?.toInt();
    final tg = id == null ? null : _byFileId[id];
    if (tg == null) return;
    final wasCompleted = tg.completed;
    tg.applyFile(file);
    if (tg.completed && !wasCompleted) {
      DeviceChannel.telegramDownloadDone(tg.title);
      unawaited(_setActive(tg.fileId, false));
    }
    _syncNotification();
    notifyListeners();
  }

  /// Empieza o reanuda la descarga (TDLib sigue desde donde iba).
  Future<void> download(TgFile file) async {
    final client = _client;
    if (client == null) return;
    _listen();
    file.downloading = true;
    unawaited(_setActive(file.fileId, true));
    notifyListeners();
    try {
      final res = await client.send({
        '@type': 'downloadFile',
        'file_id': file.fileId,
        'priority': 16,
        'offset': 0,
        'limit': 0,
        'synchronous': false,
      });
      _onFile(res);
    } catch (e) {
      file.downloading = false;
      _error = 'No se pudo descargar ${file.title}.';
      notifyListeners();
    }
  }

  /// Pausa la descarga (lo ya bajado se conserva).
  Future<void> pause(TgFile file) async {
    unawaited(_setActive(file.fileId, false));
    await _client?.send({
      '@type': 'cancelDownloadFile',
      'file_id': file.fileId,
      'only_if_pending': false,
    });
    file.downloading = false;
    _syncNotification();
    notifyListeners();
  }

  /// Borra el archivo del teléfono (sigue en el chat del bot).
  Future<void> remove(TgFile file, {bool verifyRemoval = false}) async {
    // Recibido por Wi-Fi (no es de TDLib).
    if (file.fileId < 0) {
      return ReceivedStore.instance.delete(file, verifyRemoval: verifyRemoval);
    }
    final client = _client;
    final path = file.localPath;
    final outsideTelegram =
        verifyRemoval && LegacyDownloads.isOutsideTelegram(path);
    if (verifyRemoval && client == null && !outsideTelegram) {
      throw StateError('Telegram está desconectado');
    }
    unawaited(_setActive(file.fileId, false));
    await LegacyDownloads.forget(
      file.messageId,
      path,
      verifyRemoval: verifyRemoval,
    );
    if (!outsideTelegram) {
      await client?.send({'@type': 'deleteFile', 'file_id': file.fileId});
    }
    if (verifyRemoval && path.isNotEmpty && await File(path).exists()) {
      throw FileSystemException('No se pudo liberar el archivo original', path);
    }
    file
      ..downloaded = 0
      ..downloading = false
      ..completed = false
      ..localPath = '';
    _syncNotification();
    notifyListeners();
  }

  /// Chat del bot (para abrirlo en la app de Telegram si hace falta).
  int? get botChatId => _botChatId;

  /// Notificación con el progreso total de las descargas activas.
  void _syncNotification() {
    final active = _files.where((f) => f.downloading && !f.completed).toList();
    if (active.isEmpty) {
      DeviceChannel.telegramDownloadStop();
      return;
    }
    final total = active.fold<int>(0, (s, f) => s + f.size);
    final done = active.fold<int>(0, (s, f) => s + f.downloaded);
    final waiting = !TelegramService.instance.online.value;
    DeviceChannel.telegramDownloadProgress(
      percent: total > 0 ? (done * 100 ~/ total) : -1,
      title: waiting
          ? 'Esperando conexión con Telegram'
          : active.length == 1
          ? 'Descargando de Telegram'
          : 'Descargando ${active.length} archivos de Telegram',
      text: active.length == 1 ? active.first.title : null,
    );
  }

  /// Al desconectar Telegram se vacía la lista.
  void clear() {
    final listener = _onlineListener;
    if (listener != null) {
      TelegramService.instance.online.removeListener(listener);
      _onlineListener = null;
    }
    _session++;
    _refreshing = null;
    _pending.clear();
    _delayed.clear();
    _botChatId = null;
    _catalog.clear();
    SharedPreferences.getInstance().then((p) {
      p.remove(_botChatKey);
      p.remove(_activeKey);
    });
    _sub?.cancel();
    _sub = null;
    _listening = null;
    _files.clear();
    _byFileId.clear();
    DeviceChannel.telegramDownloadStop();
    notifyListeners();
  }
}
