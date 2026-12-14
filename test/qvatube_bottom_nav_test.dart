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

  testWidgets('los nueve destinos caben y se pueden pulsar en 320 dp', (
    tester,
  ) async {
    int? tapped;
    await showNav(tester, selected: 0, onTap: (index) => tapped = index);

    expect(find.byType(Scrollable), findsNothing);
    for (final (index, item) in destinations.indexed) {
      final label = item.badgeCount > 0
          ? '${item.label}, ${item.badgeCount} novedades'
          : item.label;
      final button = find.byTooltip(label).hitTestable();
      expect(button, findsOneWidget);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      await tester.tap(button);
      expect(tapped, index);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('la etiqueta larga queda dentro del indicador activo', (
    tester,
  ) async {
    await showNav(tester, selected: 3, onTap: (_) {});

    final selection = tester.getRect(find.byKey(const Key('nav-selection')));
    final label = tester.getRect(find.text('Películas').hitTestable());
    expect(label.left, greaterThanOrEqualTo(selection.left));
    expect(label.right, lessThanOrEqualTo(selection.right));
    expect(label.bottom, lessThan(selection.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('el indicador cabe dentro de las curvas de ambos extremos', (
    tester,
  ) async {
    for (final index in [0, destinations.length - 1]) {
      await showNav(tester, selected: index, onTap: (_) {});

      final indicator = find.byKey(const Key('nav-selection'));
      final clip = find.ancestor(
        of: indicator,
        matching: find.byType(ClipRRect),
      );
      final decoration =
          tester.widget<DecoratedBox>(indicator).decoration as BoxDecoration;
      final barRadius = tester
          .widget<ClipRRect>(clip)
          .borderRadius
          .resolve(TextDirection.ltr);
      final barRect = tester.getRect(clip);
      final inset = tester.getTopLeft(indicator).dy - barRect.top;
      final selectionRadius = decoration.borderRadius!.resolve(
        TextDirection.ltr,
      );

      final outer = Path()..addRRect(barRadius.toRRect(barRect).deflate(inset));
      final selection = Path()
        ..addRRect(selectionRadius.toRRect(tester.getRect(indicator)));
      final clipped = Path.combine(PathOperation.difference, selection, outer);
      expect(
        clipped.getBounds().isEmpty,
        isTrue,
        reason: destinations[index].label,
      );
    }
  });
}
