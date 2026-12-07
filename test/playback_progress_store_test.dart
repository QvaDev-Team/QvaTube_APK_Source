import 'package:flutter_test/flutter_test.dart';
import 'package:qvatube_apk/core/media/playback_progress_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PlaybackProgressStore.resetForTest();
  });

  test('clave: catálogo, archivo local o nada', () {
    expect(
      PlaybackProgressStore.keyFor(chatId: -100, msgId: 5),
      'c:-100:5',
    );
    expect(
      PlaybackProgressStore.keyFor(
        chatId: 0,
        msgId: 9,
        localPath: '/sdcard/peli.mkv',
      ),
      'f:/sdcard/peli.mkv',
    );
    expect(PlaybackProgressStore.keyFor(chatId: 0, msgId: 0), isNull);
  });

  test('guarda y recupera la posición (también tras reiniciar)', () async {
    const key = 'f:/sdcard/peli.mkv';
    await PlaybackProgressStore.save(
      key,
      positionSeconds: 1234.5,
      durationSeconds: 5400,
    );
    expect(await PlaybackProgressStore.read(key), 1234.5);

    // Simula cerrar y abrir la app: se lee de SharedPreferences.
    PlaybackProgressStore.resetForTest();
    expect(await PlaybackProgressStore.read(key), 1234.5);
  });

  test('al terminar el video se borra y vuelve a empezar de cero', () async {
    const key = 'c:1:2';
    await PlaybackProgressStore.save(
      key,
      positionSeconds: 600,
      durationSeconds: 3000,
    );
    await PlaybackProgressStore.save(
      key,
      positionSeconds: 2995,
      durationSeconds: 3000,
    );
    expect(await PlaybackProgressStore.read(key), isNull);
  });

  test('los primeros segundos no cuentan como progreso', () async {
    await PlaybackProgressStore.save(
      'c:1:3',
      positionSeconds: 2,
      durationSeconds: 3000,
    );
    expect(await PlaybackProgressStore.read('c:1:3'), isNull);
  });
}
