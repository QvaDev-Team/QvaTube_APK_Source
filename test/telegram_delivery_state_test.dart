import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qvatube_apk/features/telegram/telegram_files.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  final manager = TelegramFiles.instance;
  const first = (chatId: -100, msgId: 1);
  const second = (chatId: -100, msgId: 2);
  const season = [first, second];
  const rows = [
    {
      'chat_id': -100,
      'msg_id': 1,
      'size': 100,
      'sent_at': '2026-12-27T01:00:00Z',
    },
    {
      'chat_id': -100,
      'msg_id': 2,
      'size': 200,
      'sent_at': '2026-12-27T01:00:00',
    },
  ];
  TgFile episode(int id, int message) => TgFile(
    messageId: message,
    fileId: id,
    name: '$id.mp4',
    kind: TgFileKind.video,
    date: DateTime.utc(2026, 12, 27, 1),
  )..size = id * 100;

  test('el historial del bot no confirma una temporada y cada llegada cuenta una vez', () async {
    manager.applyCatalog(rows);
    expect(manager.statusFor(first), DeliveryState.absent);
    expect(manager.beginDelivery(season), isTrue);
    expect(manager.beginDelivery([first]), isFalse);
    expect(manager.waitingCount, 2);
    manager.mergeIncoming([episode(1, 10), episode(1, 9)]);
    expect(manager.statusFor(first), DeliveryState.available);
    expect(manager.statusFor(second), DeliveryState.waiting);
    expect(manager.waitingCount, 1);
    expect(await manager.missingAfterRestore(season), [second]);
    manager.finishDelivery(season, delayed: true);
    expect(manager.statusFor(second), DeliveryState.delayed);
    expect(manager.beginDelivery([second]), isTrue);
    manager.mergeIncoming([episode(2, 20), episode(1, 11)]);
    expect(await manager.waitForDelivery([second], () async => rows), isTrue);
    manager.finishDelivery([second]);
    expect(manager.waitingCount, 0);
    expect(manager.files.map((f) => f.messageId), [20, 11]);
    final file = manager.visibleFile(first)!;
    await manager.hide([file]);
    expect(manager.statusFor(first), DeliveryState.absent);
    expect(await manager.missingAfterRestore(season), isEmpty);
    expect(manager.statusFor(first), DeliveryState.available);
    file.downloading = true;
    expect(manager.statusFor(first), DeliveryState.downloading);
    file.completed = true;
    expect(manager.statusFor(first), DeliveryState.downloaded);
  });

  test(
    'un envío confirmado por TDLib se conserva si la API tarda en incluirlo',
    () async {
      const source = (chatId: -100, msgId: 3);
      manager.beginDelivery([source]);
      manager.addCatalogRow({'chat_id': -100, 'msg_id': 3, 'size': 300});
      manager.applyCatalog(rows);
      expect(manager.statusFor(source), DeliveryState.waiting);
      manager.mergeIncoming([episode(3, 30)]);
      expect(manager.statusFor(source), DeliveryState.available);
      manager.finishDelivery([source]);
    },
  );
}
