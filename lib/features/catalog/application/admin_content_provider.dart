import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_client.dart';
import '../../auth/presentation/providers/auth_controller.dart';
import '../domain/catalog_models.dart';
import 'catalog_providers.dart';

// La sesión administrativa vive solo en memoria, ligada a la cuenta actual.
// Se envía únicamente al servidor principal por HTTPS.
final adminApiClientProvider = Provider<ApiClient>((ref) {
  ref.watch(
    authControllerProvider.select(
      (auth) => (auth.status, auth.user?.id, auth.user?.email),
    ),
  );
  final dio = Dio(
    BaseOptions(
      baseUrl: AppConfig.apiBaseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 30),
      contentType: Headers.jsonContentType,
      headers: const {'Accept': 'application/json'},
      followRedirects: false,
    ),
  );
  final client = ApiClient(dio: dio, sessionCookieName: 'qva_admin_session');
  ref.onDispose(() => dio.close(force: true));
  return client;
});

final adminContentProvider = NotifierProvider<AdminContentController, bool>(
  AdminContentController.new,
);

final movieTagsRevisionProvider = NotifierProvider<MovieTagsRevision, int>(
  MovieTagsRevision.new,
);

class MovieTagsRevision extends Notifier<int> {
  @override
  int build() => 0;

  void changed() => state++;
}

class AdminContentController extends Notifier<bool> {
  @override
  bool build() {
    ref.watch(adminApiClientProvider);
    return false;
  }

  Future<void> login(String username, String password) async {
    final client = ref.read(adminApiClientProvider);
    if (Uri.parse(client.dio.options.baseUrl).scheme != 'https') {
      throw const ApiException(
        'El acceso administrativo necesita una conexión HTTPS.',
      );
    }
    client.sessionCookie = null;
    state = false;
    try {
      await client.post(
        '/api/admin/login',
        body: {'username': username, 'password': password},
        operation: 'el acceso administrativo',
      );
      if (client.sessionCookie == null) {
        throw const ApiException(
          'El servidor no devolvió una sesión administrativa.',
        );
      }
      await client.get(
        '/api/admin/me',
        operation: 'la comprobación de administración',
      );
      if (!ref.mounted || ref.read(adminApiClientProvider) != client) return;
      state = true;
    } catch (_) {
      client.sessionCookie = null;
      rethrow;
    }
  }

  Future<void> logout() async {
    final client = ref.read(adminApiClientProvider);
    state = false;
    try {
      if (client.sessionCookie != null) {
        await client.post(
          '/api/admin/logout',
          operation: 'cerrar la sesión administrativa',
        );
      }
    } finally {
      client.sessionCookie = null;
    }
  }

  Future<SameNameFile> setTags(
    SameNameFile file, {
    required int? quality,
    required String? lang,
  }) async {
    final client = ref.read(adminApiClientProvider);
    if (!state || client.sessionCookie == null) {
      throw const ApiException(
        'Inicia sesión como administrador.',
        statusCode: 401,
      );
    }
    try {
      final response = await client.post(
        '/api/admin/content-tags',
        body: {
          'chat_id': file.chatId,
          'msg_id': file.msgId,
          'quality': quality,
          'lang': lang,
        },
        operation: 'guardar las etiquetas',
      );
      final data = response.data;
      if (data is! Map || data['ok'] != true) {
        throw const ApiException('El servidor no confirmó los cambios.');
      }
      final updated = SameNameFile.fromJson({
        'chat_id': file.chatId,
        'msg_id': file.msgId,
        'title': file.title,
        'size': file.size,
        'date': file.date?.toIso8601String(),
        'watched': file.watched,
        'quality': data['quality'],
        'lang': data['lang'],
      });
      if (ref.mounted && ref.read(adminApiClientProvider) == client) {
        ref.invalidate(homeGenresProvider);
        ref.invalidate(recommendationsProvider);
        ref.invalidate(favoritesProvider);
        ref.invalidate(continueWatchingProvider);
        ref.read(movieTagsRevisionProvider.notifier).changed();
      }
      return updated;
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        client.sessionCookie = null;
        if (ref.mounted && ref.read(adminApiClientProvider) == client) {
          state = false;
        }
      }
      rethrow;
    }
  }
}
