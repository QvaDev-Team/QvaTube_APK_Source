import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_flutter/lucide_flutter.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_text.dart';
import '../../../../core/widgets/app_cached_image.dart';
import '../../../../core/widgets/app_logo.dart';
import '../../../../core/widgets/glass_surface.dart';
import '../../../auth/presentation/providers/auth_controller.dart';
import '../../../catalog/application/catalog_providers.dart';
import '../../../catalog/domain/catalog_models.dart';
import 'account_menu_sheet.dart';
import 'badge_count.dart';
import 'downloads_ring_button.dart';
import 'live_stats_bar.dart';

/// Barra superior de la app (spec §6.1).
///
/// Logo de QvaTube a la izquierda; a la derecha buscador, descargas (con
/// aro de progreso) y avatar del usuario, que despliega el menú de cuenta.
class QvaTopBar extends ConsumerWidget {
  const QvaTopBar({super.key, this.showSearch = true});

  final bool showSearch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authControllerProvider);
    final user = authState.user;
    // Contador de notificaciones sin leer (`GET /api/notifications`).
    final unread = authState.isAuthenticated
        ? ref.watch(notificationsProvider).value?.unread ?? 0
        : 0;

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(child: const AppLogo(height: 30)),
                const SizedBox(width: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showSearch)
                      GlassAction(
                        label: 'Buscar',
                        onPressed: () => context.push('/buscar'),
                        child: const Icon(LucideIcons.search, size: 20),
                      ),
                    const DownloadsRingButton(),
                    if (authState.isAuthenticated)
                      GlassAction(
                        label: unread > 0
                            ? 'Notificaciones, $unread sin leer'
                            : 'Notificaciones',
                        onPressed: () => context.push('/cuenta/notificaciones'),
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            const Icon(LucideIcons.bell, size: 20),
                            if (unread > 0)
                              PositionedDirectional(
                                top: -5,
                                end: -7,
                                child: ExcludeSemantics(
                                  child: AppBadge(count: unread),
                                ),
                              ),
                          ],
                        ),
                      ),
                    _UserAvatar(
                      label: user?.initials ?? 'Q',
                      imageUrl: absoluteMediaUrl(user?.avatarUrl),
                      onTap: () => showAccountMenuSheet(context, ref),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            const LiveStatsBar(),
          ],
        ),
      ),
    );
  }
}

class _UserAvatar extends StatelessWidget {
  const _UserAvatar({required this.label, required this.onTap, this.imageUrl});

  final String label;
  final String? imageUrl;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final url = imageUrl;
    return GlassAction(
      key: const Key('user-avatar'),
      label: 'Abrir menú de cuenta',
      onPressed: onTap,
      child: ClipOval(
        child: SizedBox.square(
          dimension: 36,
          child: (url != null && url.isNotEmpty)
              ? AppCachedImage(
                  imageUrl: url,
                  fit: BoxFit.cover,
                  placeholder: _initials(label),
                  errorWidget: _initials(label),
                )
              : _initials(label),
        ),
      ),
    );
  }

  Widget _initials(String text) {
    return Center(
      child: Text(
        text,
        style: AppTextStyles.body(
          fontSize: 13,
          fontWeight: FontWeight.w800,
          color: AppColors.textPrimary,
        ),
      ),
    );
  }
}
