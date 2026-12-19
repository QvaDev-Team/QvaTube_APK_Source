import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qvatube_apk/core/network/api_client.dart';
import 'package:qvatube_apk/features/catalog/data/catalog_api.dart';
import 'package:qvatube_apk/features/catalog/domain/catalog_models.dart';
import 'package:qvatube_apk/features/home/presentation/widgets/media_card.dart';

void main() {
  test(
    'las películas sin etiquetar o de la caché antigua no muestran badges',
    () {
      for (final json in <Map<String, dynamic>>[
        {'title': 'Película'},
        {'quality': null, 'lang': null, 'qualities': [], 'langs': []},
      ]) {
        final item = CatalogItem.fromJson(json);
        expect(item.quality, isNull);
        expect(item.lang, isNull);
        expect(item.hasMovieTags, isFalse);
      }
    },
  );

  test('las etiquetas agrupadas se ordenan y admiten 360p y 480p', () {
    final item = CatalogItem.fromJson({
      'quality': 480,
      'lang': 'ES,EN',
      'qualities': [360, 720, 480, 720],
      'langs': ['EN', 'ES'],
    });
    expect(item.displayQualities, [720, 480, 360]);
    expect(item.displayLanguages, ['ES', 'EN']);
    final single = CatalogItem.fromJson({'quality': 144, 'lang': 'EN'});
    expect(single.displayQualities, [144]);
    expect(single.displayLanguages, ['EN']);
  });

  testWidgets('las etiquetas caben debajo de la portada en una tarjeta móvil', (
    tester,
  ) async {
    final item = CatalogItem.fromJson({
      'title': 'Avengers: Doomsday',
      'genres': 'Ciencia ficción, Acción',
      'qualities': [720, 240],
      'langs': ['EN'],
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 90,
              height: 90 / 0.42,
              child: MediaCard(item: item),
            ),
          ),
        ),
      ),
    );
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('240p'), findsOneWidget);
    expect(find.text('EN'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('el selector requiere dos archivos etiquetados con IDs distintos', () {
    final low = SameNameFile.fromJson({
      'chat_id': -100,
      'msg_id': 1,
      'quality': 240,
      'lang': 'EN',
    });
    final high = SameNameFile.fromJson({
      'chat_id': -100,
      'msg_id': 2,
      'quality': 720,
      'lang': 'ES,EN',
    });
    final untagged = SameNameFile.fromJson({
      'chat_id': -100,
      'msg_id': 3,
      'quality': null,
    });
    expect(SameNameFile.qualityOptions([low, low, untagged]), isEmpty);
    expect(SameNameFile.qualityOptions([low, untagged, high, low]), [
      high,
      low,
    ]);
    expect(high.qualityLabel, '720p · ES · EN');
  });

  test(
    'el catálogo envía los filtros de calidad e idioma al servidor',
    () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://example.test'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.path, '/api/movies');
            expect(options.queryParameters['cat'], 'movie');
            expect(options.queryParameters['quality'], 360);
            expect(options.queryParameters['lang'], 'ES');
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'items': []},
              ),
            );
          },
        ),
      );
      await CatalogApi(ApiClient(dio: dio))
          .catalog(categoryKey: 'movie', quality: 360, lang: 'ES');
      dio.close();
    },
  );
}
