import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text.dart';
import '../../../../core/widgets/focus_ring.dart';
import '../../../../core/widgets/glass_surface.dart';
import 'badge_count.dart';
import 'qvatube_bottom_nav.dart';

/// Menú lateral de QvaTube para escritorio y pantallas anchas: las mismas
/// secciones que [QvaBottomNav], en vertical, con icono y nombre.
///
/// Con poco ancho ([compact]) muestra solo los iconos.
class QvaSideNav extends StatelessWidget {
  const QvaSideNav({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
    this.compact = false,
    this.focusNodes,
  });

  final List<QvaBottomNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final bool compact;

  /// Foco de cada sección (mando de la tele): [HomeShell] lo usa para
  /// volver al menú desde el contenido.
  final List<FocusNode>? focusNodes;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 8),
      child: SizedBox(
        width: compact ? 62 : 200,
        child: GlassSurface(
          blur: false,
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 7),
            children: [
              for (var i = 0; i < items.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: _SideNavButton(
                    item: items[i],
                    selected: i == currentIndex,
                    compact: compact,
                    onTap: () => onTap(i),
                    focusNode: focusNodes?[i],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SideNavButton extends StatefulWidget {
  const _SideNavButton({
    required this.item,
    required this.selected,
    required this.compact,
    required this.onTap,
    this.focusNode,
  });

  final QvaBottomNavItem item;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;
  final FocusNode? focusNode;

  @override
  State<_SideNavButton> createState() => _SideNavButtonState();
}

class _SideNavButtonState extends State<_SideNavButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final selected = widget.selected;
    final color = selected ? const Color(0xFFFFA09A) : AppColors.textSecondary;
    final icon = Icon(
      selected ? (item.activeIcon ?? item.icon) : item.icon,
      size: 22,
      color: color,
    );
    // Badge de estrenos en la esquina superior derecha del icono.
    final iconWithBadge = item.badgeCount > 0
        ? Stack(
            clipBehavior: Clip.none,
            children: [
              icon,
              Positioned(
                right: -10,
                top: -7,
                child: AppBadge(count: item.badgeCount),
              ),
            ],
          )
        : icon;

    // InkWell: ratón (cursor de mano y hover) y teclado (Tab + Intro).
    final button = FocusRing(
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          focusNode: widget.focusNode,
          onTap: widget.onTap,
          onHover: (value) => setState(() => _hover = value),
          onFocusChange: (value) => setState(() => _hover = value),
          borderRadius: BorderRadius.circular(AppRadii.md),
          hoverColor: Colors.transparent,
          focusColor: Colors.transparent,
          splashColor: AppColors.accent.withValues(alpha: 0.12),
          child: AnimatedContainer(
            duration: glassMotion(context, 180),
            height: 48,
            padding: EdgeInsets.symmetric(horizontal: widget.compact ? 0 : 14),
            decoration: BoxDecoration(
              color: _hover ? const Color(0x26FFFFFF) : Colors.transparent,
              gradient: selected
                  ? GlassSurface.finish(
                      BorderRadius.circular(AppRadii.md),
                      accented: true,
                    ).gradient
                  : null,
              borderRadius: BorderRadius.circular(AppRadii.md),
              border: selected
                  ? Border.all(color: const Color(0xB0FF655E))
                  : null,
            ),
            child: widget.compact
                ? Center(child: iconWithBadge)
                : Row(
                    children: [
                      iconWithBadge,
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.body(
                            fontSize: 14,
                            fontWeight: selected
                                ? FontWeight.w800
                                : FontWeight.w600,
                            color: selected || _hover
                                ? AppColors.textPrimary
                                : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );

    return widget.compact
        ? Tooltip(message: item.label, child: button)
        : button;
  }
}
