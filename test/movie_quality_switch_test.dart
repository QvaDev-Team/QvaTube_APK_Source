import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:qvatube_apk/core/media/playback_progress_store.dart';
import 'package:qvatube_apk/core/network/api_client.dart';
import 'package:qvatube_apk/core/network/api_providers.dart';
import 'package:qvatube_apk/features/catalog/domain/catalog_models.dart';
import 'package:qvatube_apk/features/home/presentation/widgets/media_player_screen.dart';

class _VideoPlatform extends VideoPlayerPlatform {
  final positions = <int, Duration>{};
  final opened = <String>[];

  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    opened.add(options.dataSource.uri!);
    positions[opened.length] = Duration.zero;
    return opened.length;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream.value(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(minutes: 90),
      size: const Size(1280, 720),
    ),
  );
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Future<void> setAllowBackgroundPlayback(bool allowBackgroundPlayback) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> play(int playerId) async {
    // Simula un motor que pierde el salto inicial al comenzar a reproducir.
    if (playerId == 2) positions[playerId] = Duration.zero;
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async =>
      positions[playerId] = position;
  @override
  Future<Duration> getPosition(int playerId) async => positions[playerId]!;
}

void main() {
  testWidgets(
    'el cambio de calidad respeta el HEAD y reconfirma el segundo real después de iniciar el otro archivo',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      PlaybackProgressStore.resetForTest();
      final previous = VideoPlayerPlatform.instance;
      final video = _VideoPlatform();
      VideoPlayerPlatform.instance = video;
      addTearDown(() {
        VideoPlayerPlatform.instance = previous;
        PlaybackProgressStore.resetForTest();
      });
      final dio = Dio(BaseOptions(baseUrl: 'https://example.test/'));
      final client = ApiClient(dio: dio);
      var reject = true;
      final heads = <String>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            var status = 200;
            if (options.method == 'HEAD') {
              heads.add(options.uri.path);
              if (options.uri.path.endsWith('/2') && reject) status = 403;
            }
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: status,
                data: {'ok': true, 'files': []},
              ),
            );
          },
        ),
      );
      addTearDown(dio.close);
      final session = ActiveMediaSession.instance;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(client)],
          child: Consumer(
            builder: (_, ref, _) {
              session.attachRef(ref);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.runAsync(() async {
        try {
          await session.startPlaylist(const [
            PlayableMediaItem(
              chatId: -100,
              msgId: 1,
              title: 'Película',
              initialPositionSeconds: 120,
            ),
          ]);
          expect(session.error, isNull);
          video.positions[1] = const Duration(seconds: 133);
          const other = SameNameFile(chatId: -100, msgId: 2, quality: 480);
          await session.changeQuality(other);
          expect(session.currentItem?.msgId, 1);
          expect(video.opened.length, 1);
          reject = false;
          await session.changeQuality(other);
          expect(session.error, isNull);
          expect(session.currentItem?.msgId, 2);
          expect(video.positions[2], const Duration(seconds: 133));
          expect(session.isPlaying, isTrue);
          expect(heads.where((path) => path.endsWith('/2')).length, 2);
        } finally {
          await session.stopAndClose();
        }
      });
    },
  );
}
