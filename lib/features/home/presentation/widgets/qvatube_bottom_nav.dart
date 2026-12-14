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

/// Cápsula flotante con una selección deslizante y destinos de 48 dp.
class QvaBottomNav extends StatefulWidget {
  const QvaBottomNav({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
  });

  final List<QvaBottomNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;

  @override
  State<QvaBottomNav> createState() => _QvaBottomNavState();
}

class _QvaBottomNavState extends State<QvaBottomNav> {
  static const _height = 58.0;
  static const _radius = BorderRadius.all(Radius.circular(29));
  final _destinationKeys = <int, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _revealSelection(animate: false);
  }

  @override
  void didUpdateWidget(covariant QvaBottomNav oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex) _revealSelection();
  }

  void _revealSelection({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _destinationKeys[widget.currentIndex]?.currentContext;
      if (!mounted || target == null) return;
      Scrollable.ensureVisible(
        target,
        alignment: 0.5,
        duration: animate ? glassMotion(context, 240) : Duration.zero,
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 650),
          child: GlassSurface(
            radius: _radius,
            child: SizedBox(
              height: _height,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final slot = math.max(
                    48.0,
                    constraints.maxWidth / widget.items.length,
                  );
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        AnimatedPositionedDirectional(
                          duration: glassMotion(context, 240),
                          curve: Curves.easeOutCubic,
                          start: slot * widget.currentIndex + 3,
                          top: 4,
                          bottom: 4,
                          width: slot - 6,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration:
                                  GlassSurface.finish(
                                    _radius,
                                    accented: true,
                                  ).copyWith(
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Color(0x48FF2940),
                                        blurRadius: 10,
                                      ),
                                    ],
                                  ),
                            ),
                          ),
                        ),
                        Row(
                          children: [
                            for (var i = 0; i < widget.items.length; i++)
                              SizedBox(
                                width: slot,
                                height: _height,
                                child: _NavButton(
                                  key: _destinationKeys.putIfAbsent(
                                    i,
                                    GlobalKey.new,
                                  ),
                                  item: widget.items[i],
                                  isActive: i == widget.currentIndex,
                                  onTap: () => widget.onTap(i),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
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
    super.key,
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
    final duration = glassMotion(context, 180);

    return Semantics(
      button: true,
      selected: isActive,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: FocusRing(
          borderRadius: BorderRadius.circular(23),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(23),
            child: ExcludeSemantics(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      AnimatedScale(
                        scale: isActive ? 1.08 : 1,
                        duration: duration,
                        child: Icon(
                          isActive ? item.activeIcon ?? item.icon : item.icon,
                          color: color,
                          size: 22,
                        ),
                      ),
                      if (item.badgeCount > 0)
                        PositionedDirectional(
                          end: -9,
                          top: -5,
                          child: AppBadge(count: item.badgeCount, maxCount: 99),
                        ),
                    ],
                  ),
                  AnimatedSize(
                    duration: duration,
                    curve: Curves.easeOut,
                    child: isActive
                        ? Padding(
                            padding: const EdgeInsets.fromLTRB(4, 3, 4, 0),
                            child: Text(
                              item.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.body(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: color,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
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
