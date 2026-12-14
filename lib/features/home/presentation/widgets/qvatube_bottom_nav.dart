import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text.dart';
import '../../../../core/widgets/focus_ring.dart';
import '../../../../core/widgets/glass_surface.dart';
import 'badge_count.dart';

class QvaBottomNavItem {
  const QvaBottomNavItem({
    required this.label,
    required this.icon,
    this.activeIcon,
    this.badgeCount = 0,
  });

  final String label;
  final IconData icon;
  final IconData? activeIcon;
  final int badgeCount;
}

/// Cápsula flotante que reparte las secciones en todo el ancho disponible.
class QvaBottomNav extends StatelessWidget {
  const QvaBottomNav({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
  });

  static const _height = 50.0;
  static const _buttonRadius = BorderRadius.all(Radius.circular(12));

  final List<QvaBottomNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 650),
          child: SizedBox(
            height: _height,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final slot = constraints.maxWidth / items.length;
                final barRadius = math.min(18.0, slot / 2);
                final inset = math.min(4.0, barRadius);
                final selectionRadius = BorderRadius.circular(
                  barRadius - inset,
                );
                return RepaintBoundary(
                  child: GlassSurface(
                    radius: BorderRadius.circular(barRadius),
                    blur: false,
                    child: Stack(
                      children: [
                        // Las curvas de los extremos comparten centro y
                        // conservan el mismo margen a lo largo de todo el borde.
                        AnimatedPositionedDirectional(
                          duration: glassMotion(context, 200),
                          curve: Curves.easeOutCubic,
                          start: slot * currentIndex + inset,
                          top: inset,
                          bottom: inset,
                          width: slot - 2 * inset,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              key: const Key('nav-selection'),
                              decoration: GlassSurface.finish(
                                selectionRadius,
                                accented: true,
                              ),
                            ),
                          ),
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < items.length; i++)
                              Expanded(
                                child: _NavButton(
                                  item: items[i],
                                  isActive: i == currentIndex,
                                  onTap: () => onTap(i),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.item,
    required this.isActive,
    required this.onTap,
  });

  final QvaBottomNavItem item;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = isActive ? const Color(0xFFFFA09A) : AppColors.textSecondary;
    final label = item.badgeCount > 0
        ? '${item.label}, ${item.badgeCount} novedades'
        : item.label;

    return Semantics(
      button: true,
      selected: isActive,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: FocusRing(
          borderRadius: QvaBottomNav._buttonRadius,
          child: InkWell(
            onTap: onTap,
            borderRadius: QvaBottomNav._buttonRadius,
            child: ExcludeSemantics(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        isActive ? item.activeIcon ?? item.icon : item.icon,
                        color: color,
                        size: 19,
                      ),
                      if (isActive)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 2, 4, 0),
                          child: SizedBox(
                            height: 12,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                item.label,
                                maxLines: 1,
                                style: AppTextStyles.body(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: color,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (item.badgeCount > 0)
                    PositionedDirectional(
                      end: 2,
                      top: 4,
                      child: AppBadge(
                        count: item.badgeCount,
                        maxCount: 99,
                        compact: true,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
