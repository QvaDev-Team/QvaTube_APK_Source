import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text.dart';
import '../../../../core/widgets/glass_surface.dart';
import '../../../catalog/application/catalog_providers.dart';

/// Barra o cápsula horizontal de estadísticas en tiempo real (spec de la imagen):
/// 🔴 {N} conectados   ▶ {N}/{Total} viendo   ✨ {N} nuevo hoy   📥 {N} hoy
class LiveStatsBar extends ConsumerWidget {
  const LiveStatsBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final statsAsync = ref.watch(siteStatsProvider);

    return statsAsync.when(
      loading: () => _buildContent(
        online: null,
        watchingNow: null,
        watchingCap: null,
        newToday: null,
        downloadsToday: null,
      ),
      error: (_, _) => const SizedBox.shrink(),
      data: (stats) => _buildContent(
        online: stats.onlineNow ?? 0,
        watchingNow: stats.watchingNow ?? 0,
        watchingCap: stats.watchingCapacity ?? 20,
        newToday: stats.newToday ?? 0,
        downloadsToday: stats.activityToday ?? stats.totalDownloads ?? 0,
      ),
    );
  }

  Widget _buildContent({
    required int? online,
    required int? watchingNow,
    required int? watchingCap,
    required int? newToday,
    required int? downloadsToday,
  }) {
    final stats = [
      (
        Icons.local_fire_department_rounded,
        online?.toString() ?? '–',
        'conectados',
      ),
      (
        Icons.play_arrow_rounded,
        watchingNow == null ? '–/–' : '$watchingNow/${watchingCap ?? 20}',
        'viendo',
      ),
      (Icons.star_rounded, newToday?.toString() ?? '–', 'nuevo hoy'),
      (Icons.favorite_rounded, downloadsToday?.toString() ?? '–', 'hoy'),
    ];
    return GlassSurface(
      radius: BorderRadius.circular(AppRadii.pill),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < stats.length; i++) ...[
              if (i > 0)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: SizedBox(
                    height: 12,
                    width: 1,
                    child: ColoredBox(color: Color(0x50F6BDC5)),
                  ),
                ),
              _StatPill(
                icon: Icon(
                  stats[i].$1,
                  size: 14,
                  color: const Color(0xFFFF635C),
                ),
                value: stats[i].$2,
                label: stats[i].$3,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatPill extends StatelessWidget {
  const _StatPill({
    required this.icon,
    required this.value,
    required this.label,
  });

  final Widget icon;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        icon,
        const SizedBox(width: 4),
        Text(
          value,
          style: AppTextStyles.mono(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: const Color(0xFFE5E7EB),
          ),
        ),
        const SizedBox(width: 3.5),
        Text(
          label,
          style: AppTextStyles.body(
            fontSize: 10.5,
            color: const Color(0xFF9CA3AF),
          ),
        ),
      ],
    );
  }
}
