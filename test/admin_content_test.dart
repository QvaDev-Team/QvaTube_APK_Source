import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qvatube_apk/core/network/api_client.dart';
import 'package:qvatube_apk/features/catalog/application/admin_content_provider.dart';
import 'package:qvatube_apk/features/catalog/domain/catalog_models.dart';

class _AdminServer implements HttpClientAdapter {
  bool expired = false;
  Map<String, dynamic>? tags;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final headers = {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    };
    if (options.path == '/api/admin/login') {
      expect(options.headers['cookie'], isNull);
      headers['set-cookie'] = [
        'qva_session=user-cookie; Path=/',
        'qva_admin_session=admin-cookie==; Path=/; HttpOnly',
      ];
    } else {
      expect(options.headers['cookie'], 'qva_admin_session=admin-cookie==');
    }
    if (options.path == '/api/admin/content-tags') {
      if (expired) {
        return ResponseBody.fromString(
          '{"error":"expired"}',
          401,
          headers: headers,
        );
      }
      tags = Map<String, dynamic>.from(options.data as Map);
      return ResponseBody.fromString(
        jsonEncode({
          'ok': true,
          'quality': tags!['quality'],
          'lang': tags!['lang'],
        }),
        200,
        headers: headers,
      );
    }
    return ResponseBody.fromString('{"ok":true}', 200, headers: headers);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('el acceso administrativo separa la cookie y permite editar y borrar las etiquetas de un archivo', () async {
    final server = _AdminServer();
    final dio = Dio(BaseOptions(baseUrl: 'https://example.test/'))
      ..httpClientAdapter = server;
    final client = ApiClient(dio: dio, sessionCookieName: 'qva_admin_session');
    final container = ProviderContainer(
      overrides: [adminApiClientProvider.overrideWithValue(client)],
    );
    addTearDown(container.dispose);
    addTearDown(dio.close);
    final admin = container.read(adminContentProvider.notifier);
    const file = SameNameFile(chatId: -100, msgId: 456);
    await expectLater(
      admin.setTags(file, quality: 720, lang: 'ES'),
      throwsA(isA<ApiException>()),
    );
    await admin.login('usuario', 'clave');
    expect(container.read(adminContentProvider), isTrue);
    final tagged = await admin.setTags(file, quality: 720, lang: 'ES,EN');
    expect(server.tags, {
      'chat_id': -100,
      'msg_id': 456,
      'quality': 720,
      'lang': 'ES,EN',
    });
    expect(tagged.qualityLabel, '720p · ES · EN');
    final cleared = await admin.setTags(tagged, quality: null, lang: null);
    expect(cleared.qualityLabel, isEmpty);
    expect(container.read(movieTagsRevisionProvider), 2);
    server.expired = true;
    await expectLater(
      admin.setTags(file, quality: 480, lang: 'EN'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 401)),
    );
    expect(container.read(adminContentProvider), isFalse);
    expect(client.sessionCookie, isNull);
  });
}
