import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/compact_number.dart';
import '../../../../core/theme/app_text.dart';
import '../../../../core/widgets/app_cached_image.dart';
import '../../../../core/widgets/focus_ring.dart';
import '../../../catalog/domain/catalog_models.dart';

/// Tarjeta de contenido multimedia (spec §6.3).
///
/// - Póster 2:3 (o 1:1 para música/TV).
/// - Cinta "NUEVO" en la esquina superior izquierda.
/// - Badge inferior derecho con el tamaño o la cantidad de episodios.
/// - Badge inferior izquierdo con la popularidad.
/// - Barra de progreso roja pegada al borde inferior.
class MediaCard extends StatelessWidget {
  const MediaCard({
    super.key,
    required this.item,
    this.width,
    this.onTap,
    this.onRemove,
    this.showProgress = true,
    this.showNewBadge = true,
  });

  final CatalogItem item;
  final double? width;
  final VoidCallback? onTap;

  /// Muestra una "×" arriba a la derecha (p. ej. "Seguir donde quedaste").
  final VoidCallback? onRemove;
  final bool showProgress;
  final bool showNewBadge;

  @override
  Widget build(BuildContext context) {
    final posterUrl = item.posterUrl;
    final badge = item.bottomBadge;

    return SizedBox(
      width: width,
      child: FocusRing(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              AspectRatio(
                aspectRatio: item.square ? 1 : 2 / 3,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x7A000000),
                            blurRadius: 8,
                            offset: Offset(0, 4),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                        child: posterUrl.isEmpty
                            ? _PosterPlaceholder(icon: item.categoryIcon)
                            : AppCachedImage(
                                imageUrl: posterUrl,
                                fit: BoxFit.cover,
                                placeholder: const _PosterPlaceholder(),
                                errorWidget: _PosterPlaceholder(
                                  icon: item.categoryIcon,
                                ),
                              ),
                      ),
                    ),
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          border: Border.all(color: const Color(0x4AF6BDC5)),
                        ),
                      ),
                    ),
                    if (item.isNew && showNewBadge)
                      Positioned(
                        left: 4,
                        top: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.accent,
                            borderRadius: BorderRadius.circular(AppRadii.sm),
                          ),
                          child: Text(
                            'NUEVO',
                            style: AppTextStyles.mono(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: AppColors.accentInk,
                            ),
                          ),
                        ),
                      ),
                    if (onRemove != null)
                      Positioned(
                        right: 4,
                        top: 4,
                        child: Material(
                          color: const Color(0xB30A0A0B),
                          shape: const CircleBorder(
                            side: BorderSide(color: Colors.white24),
                          ),
                          child: InkWell(
                            onTap: onRemove,
                            customBorder: const CircleBorder(),
                            child: const Padding(
                              padding: EdgeInsets.all(4),
                              child: Icon(
                                Icons.close,
                                size: 12,
                                color: Colors.white70,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if ((item.popularity ?? 0) > 0)
                      Positioned(
                        left: 4,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xDA1D151E),
                            borderRadius: BorderRadius.circular(AppRadii.sm),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.local_fire_department,
                                size: 9,
                                color: AppColors.accent,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                formatCompactNumber(item.popularity!),
                                style: AppTextStyles.mono(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (badge.isNotEmpty || item.dupCount > 1)
                      Positioned(
                        right: 4,
                        bottom: 6,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // Varios archivos con el mismo nombre agrupados en
                            // esta tarjeta (`dup_count`), encima del tamaño.
                            if (item.dupCount > 1)
                              Container(
                                margin: badge.isNotEmpty
                                    ? const EdgeInsets.only(bottom: 3)
                                    : null,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.accent,
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.sm,
                                  ),
                                ),
                                child: Text(
                                  '${item.dupCount} archivos',
                                  style: AppTextStyles.mono(
                                    fontSize: 9,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.accentInk,
                                  ),
                                ),
                              ),
                            if (badge.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xDA1D151E),
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.sm,
                                  ),
                                ),
                                child: Text(
                                  badge,
                                  style: AppTextStyles.mono(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    if (showProgress && (item.progressPct ?? 0) > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: (item.progressPct! / 100).clamp(0, 1),
                          minHeight: 3,
                          backgroundColor: Colors.transparent,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Text(
                item.title ?? 'Sin título',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.body(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                ),
              ),
              if (item.artist != null && item.artist!.isNotEmpty)
                Text(
                  item.artist!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.body(
                    fontSize: 10.5,
                    color: AppColors.textMuted,
                  ),
                )
              else if (item.genres != null && item.genres!.isNotEmpty)
                Text(
                  item.genres!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.body(
                    fontSize: 10.5,
                    color: AppColors.textMuted,
                  ),
                ),
              if (item.hasMovieTags) ...[
                const SizedBox(height: 3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: MovieTagBadges(
                    qualities: item.displayQualities,
                    languages: item.displayLanguages,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Etiquetas manuales del catálogo y de cada archivo de película.
class MovieTagBadges extends StatelessWidget {
  const MovieTagBadges({
    super.key,
    required this.qualities,
    required this.languages,
  });

  final List<int> qualities;
  final List<String> languages;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 4,
    runSpacing: 4,
    children: [
      for (final quality in qualities)
        _badge('${quality}p', AppColors.accent, outlined: true),
      for (final language in languages) _badge(language, AppColors.textPrimary),
    ],
  );

  Widget _badge(String text, Color color, {bool outlined = false}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
    decoration: BoxDecoration(
      color: outlined
          ? AppColors.accent.withValues(alpha: 0.1)
          : AppColors.surfaceSecondary,
      borderRadius: BorderRadius.circular(4),
      border: outlined ? Border.all(color: color.withValues(alpha: 0.7)) : null,
    ),
    child: Text(
      text,
      style: AppTextStyles.body(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    ),
  );
}

class _PosterPlaceholder extends StatelessWidget {
  const _PosterPlaceholder({this.icon});

  final String? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.surface,
      alignment: Alignment.center,
      child: Icon(_iconFor(icon), color: AppColors.textMuted, size: 24),
    );
  }

  static IconData _iconFor(String? key) {
    return switch (key) {
      'sparkle' => Icons.auto_awesome,
      'book' => Icons.menu_book,
      'music' => Icons.music_note,
      'heart' => Icons.favorite_border,
      'tv' => Icons.tv,
      _ => Icons.movie_filter_outlined,
    };
  }
}

/// Fila horizontal de tarjetas.
class MediaCarousel extends StatelessWidget {
  const MediaCarousel({
    super.key,
    required this.items,
    this.itemWidth = 122,
    this.onTap,
    this.onRemove,
    this.showNewBadge = true,
  });

  final List<CatalogItem> items;
  final double itemWidth;
  final ValueChanged<CatalogItem>? onTap;
  final ValueChanged<CatalogItem>? onRemove;
  final bool showNewBadge;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height:
          itemWidth * 1.5 +
          60 +
          (items.any((item) => item.hasMovieTags) ? 20 : 0),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (context, index) => const SizedBox(width: 10),
        itemBuilder: (context, index) {
          final item = items[index];
          return MediaCard(
            width: itemWidth,
            item: item,
            showNewBadge: showNewBadge,
            onTap: onTap == null ? null : () => onTap!(item),
            onRemove: onRemove == null ? null : () => onRemove!(item),
          );
        },
      ),
    );
  }
}
