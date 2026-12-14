import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:qvatube_apk/features/catalog/application/catalog_providers.dart';
import 'package:qvatube_apk/features/catalog/domain/catalog_models.dart';
import 'package:qvatube_apk/features/home/presentation/home_shell.dart';
import 'package:qvatube_apk/features/home/presentation/widgets/content_detail_sheet.dart';
import 'package:qvatube_apk/features/home/presentation/widgets/qvatube_top_bar.dart';

void main() {
  testWidgets('el catálogo pasa bajo la cabecera y el detalle queda debajo', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const itemKey = Key('poster-de-prueba');
    final router = GoRouter(
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (_, _, shell) => HomeShell(navigationShell: shell),
          branches: [
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/',
                  builder: (context, _) => ListView(
                    padding: MediaQuery.paddingOf(context),
                    children: [
                      SizedBox(
                        key: itemKey,
                        height: 100,
                        child: TextButton(
                          onPressed: () => showContentDetailSheet(
                            context,
                            const CatalogItem(title: 'Película de prueba'),
                          ),
                          child: const Text('Abrir detalle'),
                        ),
                      ),
                      const SizedBox(height: 1000),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          newContentCountsProvider.overrideWith((_) async => const {}),
          siteStatsProvider.overrideWith((_) async => const SiteStats()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(BackdropFilter), findsNothing);
    final topBar = find.byType(QvaTopBar);
    final header = tester.getRect(topBar);
    final item = find.byKey(itemKey);
    expect(tester.getTopLeft(item).dy, greaterThanOrEqualTo(header.bottom));
    await tester.drag(find.byType(ListView), const Offset(0, -60));
    await tester.pumpAndSettle();

    expect(tester.getRect(topBar), header);
    expect(tester.getTopLeft(item).dy, lessThan(header.bottom));

    tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Abrir detalle'));
    await tester.pumpAndSettle();

    final sheet = find.byType(DraggableScrollableSheet);
    expect(tester.getTopLeft(sheet).dy, greaterThan(header.bottom));
    await tester.drag(
      find.descendant(of: sheet, matching: find.byType(ListView)),
      const Offset(0, -150),
    );
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(sheet).dy, greaterThan(header.bottom));
  });
}
