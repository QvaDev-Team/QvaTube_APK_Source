import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qvatube_apk/core/network/api_client.dart';
import 'package:qvatube_apk/core/storage/app_preferences.dart';
import 'package:qvatube_apk/features/auth/data/auth_repository.dart';
import 'package:qvatube_apk/features/auth/domain/auth_models.dart';
import 'package:qvatube_apk/features/auth/presentation/providers/auth_controller.dart';
import 'package:qvatube_apk/features/auth/presentation/providers/auth_providers.dart';
import 'package:qvatube_apk/features/home/presentation/widgets/player_gestures.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SlowAuth extends Fake implements AuthRepository {
  final response = Completer<AuthUser>();
  @override
  Future<AuthUser> me() => response.future;
}

void main() {
  testWidgets(
    'la sesión local abre la app mientras espera la red y respeta una revocación posterior',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SessionStore(prefs);
      await store.save('saved');
      await store.saveUser({'id': '22', 'telegram_linked': true});
      final auth = _SlowAuth();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          authRepositoryProvider.overrideWithValue(auth),
        ],
      );
      addTearDown(container.dispose);
      final pending = container
          .read(authControllerProvider.notifier)
          .restoreSession();
      await tester.pump(const Duration(seconds: 1));
      expect(container.read(authControllerProvider).canBrowse, isTrue);
      expect(container.read(authControllerProvider).user?.id, '22');
      auth.response.completeError(
        const ApiException('Caducó', statusCode: 401),
      );
      await pending;
      expect(container.read(authControllerProvider).canBrowse, isFalse);
    },
  );

  testWidgets(
    'el doble toque salta por lado sin activar el toque simple y conserva el doble clic de PC',
    (tester) async {
      final jumps = <int>[];
      var taps = 0;
      var fullscreen = false;
      Widget surface({bool desktop = false}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              height: 200,
              child: PlayerGestures(
                onTap: () => taps++,
                onSeek: jumps.add,
                onFullscreen: desktop ? () => fullscreen = true : null,
                child: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(surface());
      Future<void> twice(double x) async {
        final pos =
            tester.getTopLeft(find.byType(PlayerGestures)) + Offset(x, 100);
        await tester.tapAt(pos);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tapAt(pos);
        await tester.pump();
      }

      await twice(30);
      expect(find.byIcon(Icons.replay_10), findsOneWidget);
      await twice(270);
      expect(find.byIcon(Icons.forward_10), findsOneWidget);
      expect(jumps, [-10, 10]);
      expect(taps, 0);
      await tester.tap(find.byType(PlayerGestures));
      await tester.pump(const Duration(milliseconds: 700));
      expect(taps, 1);
      expect(find.byIcon(Icons.forward_10), findsNothing);
      await tester.pumpWidget(surface(desktop: true));
      await twice(20);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fullscreen, isTrue);
      expect(jumps, [-10, 10]);
    },
  );
}
