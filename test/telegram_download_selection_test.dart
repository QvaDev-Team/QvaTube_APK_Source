import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qvatube_apk/core/network/api_client.dart';
import 'package:qvatube_apk/features/catalog/application/catalog_providers.dart';
import 'package:qvatube_apk/features/catalog/data/catalog_api.dart';
import 'package:qvatube_apk/features/catalog/domain/catalog_models.dart';
import 'package:qvatube_apk/features/share/received_store.dart';
import 'package:qvatube_apk/features/share/wifi_share_protocol.dart';
import 'package:qvatube_apk/features/telegram/telegram_files.dart';
import 'package:qvatube_apk/features/telegram/telegram_files_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'las casillas activan la barra y un fallo conserva la selección',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});

      const paths = ['/descargas/uno.mp4', '/descargas/dos.mp4'];
      final store = ReceivedStore.instance;
      await tester.runAsync(() async {
        for (final (index, path) in paths.indexed) {
          await store.add(
            ReceivedFile(
              path: path,
              item: ShareItem(
                id: '$index',
                name: path.split('/').last,
                size: 1024,
                kind: TgFileKind.video,
              ),
              receivedAt: DateTime.utc(2026, 12, 26, index),
            ),
          );
        }
      });
      addTearDown(() async {
        for (final file in store.asTgFiles.where(
          (f) => paths.contains(f.localPath),
        )) {
          await store.delete(file);
        }
      });

      const channel = MethodChannel('qvatube/device');
      final messenger = tester.binding.defaultBinaryMessenger;
      final exports = <MethodCall>[];
      final finish = Completer<List<bool>>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'exportDownloads') return null;
        exports.add(call);
        return finish.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            catalogApiProvider.overrideWithValue(
              CatalogApi(ApiClient(remoteCallsEnabled: false)),
            ),
            siteConfigProvider.overrideWith((_) async => const SiteConfig()),
          ],
          child: const MaterialApp(home: Scaffold(body: TelegramFilesList())),
        ),
      );
      await tester.pumpAndSettle();

      final copy = find.text('Copiar a…');
      final move = find.text('Mover a…');
      final selectAll = find.text('Seleccionar todos');
      final clear = find.text('Desmarcar todos');
      final checkboxes = find.byType(Checkbox);
      expect(checkboxes, findsNWidgets(2));
      for (final action in [copy, move, selectAll, clear]) {
        expect(action, findsNothing);
      }

      await tester.tap(checkboxes.first);
      await tester.pumpAndSettle();
      expect(find.text('1 seleccionado'), findsOneWidget);
      expect(move.hitTestable(), findsOneWidget);
      await tester.tap(selectAll);
      await tester.pumpAndSettle();
      expect(find.text('2 seleccionados'), findsOneWidget);

      await tester.tap(move);
      await tester.pumpAndSettle();
      expect(find.text('¿Mover los archivos?'), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(exports, isEmpty);
      expect(find.text('2 seleccionados'), findsOneWidget);

      await tester.tap(copy);
      await tester.pump();
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          const MethodCall('onExportProgress', {
            'done': 2147483648,
            'total': 8589934592,
            'index': 1,
            'count': 2,
            'phase': 'copy',
          }),
        ),
        null,
      );
      await tester.pump();
      expect(find.text('25 %'), findsOneWidget);
      expect(find.text('Copiando · 1 de 2'), findsOneWidget);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.25,
      );
      finish.complete([true, false]);
      await tester.pumpAndSettle();
      expect(exports.single.arguments, {
        'paths': unorderedEquals(paths),
        'verify': false,
      });
      expect(find.text('1 seleccionado'), findsOneWidget);

      await tester.tap(clear);
      await tester.pumpAndSettle();
      for (final action in [copy, move, selectAll, clear]) {
        expect(action, findsNothing);
      }
      expect(tester.takeException(), isNull);
    },
  );
}
