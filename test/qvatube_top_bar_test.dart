import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:qvatube_apk/features/auth/presentation/providers/auth_controller.dart';
import 'package:qvatube_apk/features/catalog/application/catalog_providers.dart';
import 'package:qvatube_apk/features/catalog/domain/catalog_models.dart';
import 'package:qvatube_apk/features/home/presentation/widgets/badge_count.dart';
import 'package:qvatube_apk/features/home/presentation/widgets/qvatube_top_bar.dart';

class _SignedIn extends AuthController {
  @override
  AuthState build() => const AuthState(status: AuthStatus.authenticated);
}

void main() {
  Future<void> showTopBar(WidgetTester tester, {required int unread}) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(
            body: Align(alignment: Alignment.topCenter, child: QvaTopBar()),
          ),
        ),
        GoRoute(
          path: '/cuenta/notificaciones',
          builder: (_, _) => const Scaffold(body: Text('Bandeja')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_SignedIn.new),
          notificationsProvider.overrideWith(
            (_) async => (items: <NotificationItem>[], unread: unread),
          ),
          siteStatsProvider.overrideWith(
            (_) async => const SiteStats(
              onlineNow: 12345,
              watchingNow: 5,
              watchingCapacity: 20,
              newToday: 3210,
              activityToday: 151,
            ),
          ),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'coloca búsqueda y descargas a la izquierda, y la campana abre el buzón',
    (tester) async {
      await showTopBar(tester, unread: 12);

      final search = tester.getRect(find.byTooltip('Buscar'));
      final downloads = tester.getRect(find.byTooltip('Descargas'));
      final bell = find.byTooltip('Notificaciones, 12 sin leer');
      final profile = tester.getRect(find.byTooltip('Abrir menú de cuenta'));

      expect(search.left, 16);
      expect(search.right, downloads.left);
      expect(tester.getRect(bell).right, profile.left);
      expect(find.text('12'), findsOneWidget);

      final badgeCenter = tester.getCenter(find.byType(AppBadge));
      expect(tester.getRect(bell).contains(badgeCenter), isTrue);
      await tester.tapAt(badgeCenter);
      await tester.pumpAndSettle();

      expect(find.text('Bandeja'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('la campana permanece disponible cuando no hay avisos sin leer', (
    tester,
  ) async {
    await showTopBar(tester, unread: 0);

    expect(find.byTooltip('Notificaciones').hitTestable(), findsOneWidget);
    expect(find.byType(AppBadge), findsNothing);
  });

  testWidgets('las cuatro estadísticas caben sin desplazamiento en 320 dp', (
    tester,
  ) async {
    await showTopBar(tester, unread: 0);

    expect(find.byType(Scrollable), findsNothing);
    for (final label in [
      '12345 conectados',
      '5/20 viendo',
      '3210 nuevo hoy',
      '151 hoy',
    ]) {
      expect(find.byTooltip(label).hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
