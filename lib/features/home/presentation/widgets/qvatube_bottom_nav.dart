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
  static const _barRadius = BorderRadius.all(Radius.circular(22));
  static const _selectionRadius = BorderRadius.all(Radius.circular(12));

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
          child: RepaintBoundary(
            child: GlassSurface(
              radius: _barRadius,
              blur: false,
              child: SizedBox(
                height: _height,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final slot = constraints.maxWidth / items.length;
                    return Stack(
                      children: [
                        AnimatedPositionedDirectional(
                          duration: glassMotion(context, 200),
                          curve: Curves.easeOutCubic,
                          start: slot * currentIndex + 2,
                          top: 3,
                          bottom: 3,
                          width: (slot - 4).clamp(0.0, slot),
                          child: IgnorePointer(
                            child: DecoratedBox(
                              key: const Key('nav-selection'),
                              decoration: GlassSurface.finish(
                                _selectionRadius,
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
                    );
                  },
                ),
              ),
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
          borderRadius: QvaBottomNav._selectionRadius,
          child: InkWell(
            onTap: onTap,
            borderRadius: QvaBottomNav._selectionRadius,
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
