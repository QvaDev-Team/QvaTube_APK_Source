import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qvatube_apk/core/config/app_config.dart';
import 'package:qvatube_apk/core/network/api_client.dart';
import 'package:qvatube_apk/features/account/presentation/plan_payment_screen.dart';
import 'package:qvatube_apk/features/account/presentation/plan_screen.dart';
import 'package:qvatube_apk/features/catalog/data/catalog_api.dart';
import 'package:qvatube_apk/features/catalog/domain/catalog_models.dart';

void main() {
  // Mismos valores que la web (computeCupTotalPreview en js/plans.js).
  test('sin descuento por debajo del mínimo de semanas', () {
    final r = computeCupTotal(
      pricePerWeek: 20,
      weeks: 3,
      discountMinWeeks: 4,
      discountRate: 0.1,
    );
    expect(r.total, 60);
    expect(r.discounted, isFalse);
  });

  test('aplica el descuento a partir del mínimo de semanas', () {
    final r = computeCupTotal(
      pricePerWeek: 100,
      weeks: 4,
      discountMinWeeks: 4,
      discountRate: 0.1,
    );
    expect(r.total, 360);
    expect(r.discounted, isTrue);
  });

  test('la oferta de tarjeta depende de los campos del plan Ultra', () {
    const fields = {
      'card_price_usd': 16.50,
      'card_days': 95,
      'card_payment_url': 'https://checkout.example/ultra',
    };
    final ultra = PlanInfo.fromJson({'key': 'ultra', ...fields});
    expect(ultra.hasCardOffer, isTrue);
    expect(ultra.cardOffer, r'$16.50 USD por 95 días');
    expect(ultra.cardCheckoutUri, Uri.parse('https://checkout.example/ultra'));
    expect(
      PlanInfo.fromJson({'key': 'super', ...fields}).hasCardOffer,
      isFalse,
    );
    expect(
      PlanInfo.fromJson({'key': 'ultra', 'price_usd': 15}).hasCardOffer,
      isFalse,
    );
  });

  test('el envío a TropiPay usa la sesión y la URL HTTPS principal', () async {
    final dio = Dio(BaseOptions(baseUrl: AppConfig.apiBaseUrl));
    final client = ApiClient(
      dio: dio,
      fallbackBaseUrl: AppConfig.apiFallbackBaseUrl,
    )..sessionCookie = 'session-test';
    AppConfig.activateFallback(AppConfig.apiFallbackBaseUrl);
    addTearDown(AppConfig.resetToPrimary);
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          expect(
            request.uri.toString(),
            'https://qvatube.live/api/plans/subscribe-tropipay',
          );
          expect(request.headers['cookie'], 'qva_session=session-test');
          expect(request.followRedirects, isFalse);
          expect(request.data, {'upload_token': 'photo-token', 'payer': 'Ada'});
          handler.resolve(
            Response(
              requestOptions: request,
              statusCode: 200,
              data: {'ok': true, 'request_id': 123},
            ),
          );
        },
      ),
    );
    expect(
      await CatalogApi(client)
          .subscribeTropipay(uploadToken: 'photo-token', payer: 'Ada'),
      123,
    );
  });

  test(
    'una denegación de renovación prevalece sobre una aprobación anterior',
    () {
      const request = PendingPlanRequest(
        planKey: 'ultra',
        method: 'tropipay',
        createdAt: '2026-12-24T09:00:00Z',
      );
      const oldApproval = NotificationItem(
        id: 10,
        type: 'plan_approved',
        createdAt: '2026-12-23T12:00:00Z',
      );
      const denial = NotificationItem(
        id: 11,
        type: 'plan_denied',
        title: 'Pago no aprobado',
        body: 'No se encontró el comprobante.',
        createdAt: '2026-12-24T09:01:00Z',
      );
      expect(findPlanDecision([oldApproval], request), isNull);
      expect(findPlanDecision([oldApproval, denial], request), denial);
    },
  );
}
