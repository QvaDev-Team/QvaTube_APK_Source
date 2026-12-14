import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text.dart';
import '../../../../core/utils/compact_number.dart';
import '../../../../core/widgets/glass_surface.dart';
import '../../../catalog/application/catalog_providers.dart';

/// Cápsula con las cuatro estadísticas visibles en el ancho disponible.
class LiveStatsBar extends ConsumerWidget {
  const LiveStatsBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final statsAsync = ref.watch(siteStatsProvider);
    if (statsAsync.hasError && !statsAsync.hasValue) {
      return const SizedBox.shrink();
    }

    final stats = statsAsync.value;
    final online = stats == null ? null : stats.onlineNow ?? 0;
    final watching = stats == null ? null : stats.watchingNow ?? 0;
    final capacity = stats?.watchingCapacity ?? 20;
    final newToday = stats == null ? null : stats.newToday ?? 0;
    final activity = stats == null
        ? null
        : stats.activityToday ?? stats.totalDownloads ?? 0;
    final values = [
      (
        icon: Icons.local_fire_department_rounded,
        value: _number(online),
        description: '${online ?? '–'} conectados',
        label: 'conectados',
        flex: 28,
      ),
      (
        icon: Icons.play_arrow_rounded,
        value:
            '${_number(watching)}/${watching == null ? '–' : _number(capacity)}',
        description:
            '${watching ?? '–'}/${watching == null ? '–' : capacity} viendo',
        label: 'viendo',
        flex: 26,
      ),
      (
        icon: Icons.star_rounded,
        value: _number(newToday),
        description: '${newToday ?? '–'} nuevo hoy',
        label: 'nuevo hoy',
        flex: 27,
      ),
      (
        icon: Icons.favorite_rounded,
        value: _number(activity),
        description: '${activity ?? '–'} hoy',
        label: 'hoy',
        flex: 19,
      ),
    ];

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: GlassSurface(
        radius: BorderRadius.circular(AppRadii.pill),
        blur: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 6),
          child: Row(
            children: [
              for (var i = 0; i < values.length; i++) ...[
                if (i > 0)
                  const SizedBox(
                    height: 12,
                    width: 1,
                    child: ColoredBox(color: Color(0x50F6BDC5)),
                  ),
                Expanded(
                  flex: values[i].flex,
                  child: _StatPill(
                    icon: values[i].icon,
                    value: values[i].value,
                    description: values[i].description,
                    label: values[i].label,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _number(int? value) =>
      value == null ? '–' : formatCompactNumber(value);
}

class _StatPill extends StatelessWidget {
  const _StatPill({
    required this.icon,
    required this.value,
    required this.description,
    required this.label,
  });

  final IconData icon;
  final String value;
  final String description;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: description,
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 12, color: const Color(0xFFFF635C)),
                const SizedBox(width: 3),
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$value ',
                        style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      TextSpan(text: label),
                    ],
                  ),
                  maxLines: 1,
                  style: AppTextStyles.body(
                    fontSize: 10.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
