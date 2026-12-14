import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qvatube_apk/features/home/presentation/widgets/qvatube_bottom_nav.dart';

void main() {
  const destinations = [
    QvaBottomNavItem(label: 'Inicio', icon: Icons.home),
    QvaBottomNavItem(label: 'Popular', icon: Icons.local_fire_department),
    QvaBottomNavItem(label: 'TV', icon: Icons.live_tv),
    QvaBottomNavItem(label: 'Películas', icon: Icons.movie),
    QvaBottomNavItem(label: 'Series', icon: Icons.tv),
    QvaBottomNavItem(label: 'Anime', icon: Icons.auto_awesome),
    QvaBottomNavItem(label: 'Novelas', icon: Icons.favorite),
    QvaBottomNavItem(label: 'Música', icon: Icons.music_note),
    QvaBottomNavItem(label: 'Libros', icon: Icons.menu_book, badgeCount: 12),
  ];

  Future<void> showNav(
    WidgetTester tester, {
    required int selected,
    required ValueChanged<int> onTap,
  }) async {
    await tester.binding.setSurfaceSize(const Size(320, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          bottomNavigationBar: QvaBottomNav(
            items: destinations,
            currentIndex: selected,
            onTap: onTap,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('permite desplazar y pulsar el último destino en móvil', (
    tester,
  ) async {
    int? tapped;
    await showNav(tester, selected: 0, onTap: (index) => tapped = index);

    final books = find.byTooltip('Libros, 12 novedades');
    expect(books.hitTestable(), findsNothing);
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(-160, 0),
    );
    await tester.pumpAndSettle();

    expect(books.hitTestable(), findsOneWidget);
    expect(tester.getSize(books).width, greaterThanOrEqualTo(48));
    await tester.tap(books);
    expect(tapped, 8);
    expect(tester.takeException(), isNull);
  });

  testWidgets('muestra el destino activo al abrir una sección por enlace', (
    tester,
  ) async {
    await showNav(tester, selected: 8, onTap: (_) {});

    expect(find.text('Libros').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
