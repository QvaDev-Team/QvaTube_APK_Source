import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../catalog/application/admin_content_provider.dart';
import '../../../catalog/domain/catalog_models.dart';

class AdminAccessTile extends ConsumerWidget {
  const AdminAccessTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(adminContentProvider);
    return ListTile(
      leading: const Icon(
        Icons.admin_panel_settings_outlined,
        color: AppColors.accent,
      ),
      title: Text(
        active ? 'Cerrar sesión administrativa' : 'Acceso de administración',
      ),
      subtitle: Text(
        active
            ? 'Abre una película para editar sus etiquetas.'
            : 'Inicia sesión con las credenciales de administrador.',
      ),
      onTap: () async {
        if (!active) {
          await showDialog<void>(
            context: context,
            builder: (_) => const _AdminLoginDialog(),
          );
          return;
        }
        try {
          await ref.read(adminContentProvider.notifier).logout();
        } on ApiException catch (e) {
          if (context.mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(e.message)));
          }
        }
      },
    );
  }
}

class _AdminLoginDialog extends ConsumerStatefulWidget {
  const _AdminLoginDialog();

  @override
  ConsumerState<_AdminLoginDialog> createState() => _AdminLoginDialogState();
}

class _AdminLoginDialogState extends ConsumerState<_AdminLoginDialog> {
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (_busy) return;
    if (_username.text.trim().isEmpty || _password.text.isEmpty) {
      setState(() => _error = 'Escribe el usuario y la contraseña.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(adminContentProvider.notifier)
          .login(_username.text.trim(), _password.text);
      if (mounted) Navigator.of(context).pop();
    } on ApiException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.statusCode == 401
              ? 'Credenciales administrativas incorrectas.'
              : e.message,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Acceso de administración'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _username,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Usuario'),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Contraseña'),
              obscureText: true,
              onSubmitted: (_) => _login(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _busy ? null : _login,
          child: Text(_busy ? 'Conectando…' : 'Entrar'),
        ),
      ],
    ),
  );
}

Future<SameNameFile?> editMovieTags(BuildContext context, SameNameFile file) =>
    showDialog<SameNameFile>(
      context: context,
      builder: (_) => _MovieTagsDialog(file: file),
    );

class _MovieTagsDialog extends ConsumerStatefulWidget {
  const _MovieTagsDialog({required this.file});
  final SameNameFile file;

  @override
  ConsumerState<_MovieTagsDialog> createState() => _MovieTagsDialogState();
}

class _MovieTagsDialogState extends ConsumerState<_MovieTagsDialog> {
  late int _quality = widget.file.quality ?? 0;
  late String _lang = widget.file.lang ?? '';
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref
          .read(adminContentProvider.notifier)
          .setTags(
            widget.file,
            quality: _quality == 0 ? null : _quality,
            lang: _lang.isEmpty ? null : _lang,
          );
      if (mounted) Navigator.of(context).pop(result);
    } on ApiException catch (e) {
      if (mounted) {
        setState(
          () => _error = switch (e.statusCode) {
            401 => 'La sesión administrativa caducó. Vuelve a entrar desde Configuración.',
            404 => 'Este archivo ya no está en Películas.',
            _ => e.message,
          },
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Editar etiquetas'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<int>(
              initialValue: _quality,
              decoration: const InputDecoration(labelText: 'Calidad'),
              items: [
                const DropdownMenuItem(value: 0, child: Text('Sin etiqueta')),
                for (final quality in movieQualities)
                  DropdownMenuItem(value: quality, child: Text('${quality}p')),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _quality = value ?? 0),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _lang,
              decoration: const InputDecoration(labelText: 'Idioma'),
              items: const [
                DropdownMenuItem(value: '', child: Text('Sin etiqueta')),
                DropdownMenuItem(value: 'ES', child: Text('Español')),
                DropdownMenuItem(value: 'EN', child: Text('Inglés')),
                DropdownMenuItem(
                  value: 'ES,EN',
                  child: Text('Español e inglés'),
                ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _lang = value ?? ''),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Guardando…' : 'Guardar'),
        ),
      ],
    ),
  );
}
