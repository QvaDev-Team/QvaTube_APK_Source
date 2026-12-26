import 'package:flutter/material.dart';

import '../../core/platform/device_channel.dart';
import 'telegram_files.dart';

Future<void> showDownloadExportDialog(
  BuildContext context,
  TelegramFiles files,
) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (context) => _DownloadExportDialog(files: files),
);

class _DownloadExportDialog extends StatefulWidget {
  const _DownloadExportDialog({required this.files});

  final TelegramFiles files;

  @override
  State<_DownloadExportDialog> createState() => _DownloadExportDialogState();
}

class _DownloadExportDialogState extends State<_DownloadExportDialog> {
  final _selected = <String>{};
  bool _busy = false;
  String? _message;

  Future<void> _export(List<TgFile> files, {required bool move}) async {
    if (_busy) return;
    final selected = {
      for (final file in files)
        if (_selected.contains(file.localPath)) file.localPath: file,
    };
    if (selected.isEmpty) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (move) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('¿Mover los archivos?'),
            content: const Text(
              'QvaTube comprobará cada copia guardada antes de borrar la copia interna.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Mover'),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
      }
      final paths = selected.keys.toList();
      final saved = await DeviceChannel.exportDownloads(paths, verify: move);
      if (saved == null) return;
      var copied = 0;
      var moved = 0;
      for (var index = 0; index < paths.length; index++) {
        if (index >= saved.length || !saved[index]) continue;
        final path = paths[index];
        copied++;
        _selected.remove(path);
        if (move) {
          // La lista puede sincronizarse mientras Android copia los archivos.
          final file = widget.files.files
              .where(
                (f) =>
                    f.completed &&
                    f.localPath == path &&
                    f.fileId == selected[path]!.fileId,
              )
              .firstOrNull;
          if (file == null) continue;
          try {
            await widget.files.remove(file, verifyRemoval: true);
            moved++;
          } catch (_) {
            // La copia externa ya está guardada. El resultado distingue este caso.
          }
        }
      }
      final failed = paths.length - copied;
      final kept = move ? copied - moved : 0;
      _message = [
        if (!move && copied > 0) 'Se copiaron $copied archivos.',
        if (move && moved > 0) 'Se movieron $moved archivos.',
        if (kept > 0)
          'Se guardaron $kept copias. No se pudo confirmar el borrado de sus originales.',
        if (failed > 0)
          'No se pudieron guardar $failed archivos. Puedes reintentarlo.',
      ].join(' ');
    } catch (_) {
      _message =
          'No se pudo exportar. Elige otra carpeta e inténtalo de nuevo.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.files,
    builder: (context, _) {
      final files = {
        for (final file in widget.files.files)
          if (file.completed && file.localPath.isNotEmpty) file.localPath: file,
      }.values.toList();
      final hasSelection = files.any(
        (file) => _selected.contains(file.localPath),
      );
      return PopScope(
        canPop: !_busy,
        child: AlertDialog(
          title: const Text('Exportar descargas'),
          content: SizedBox(
            width: 380,
            height: MediaQuery.sizeOf(context).height * 0.45,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Marca los archivos que quieres guardar fuera de QvaTube.',
                ),
                if (_busy) const LinearProgressIndicator(),
                Expanded(
                  child: ListView.builder(
                    itemCount: files.length,
                    itemBuilder: (context, index) {
                      final file = files[index];
                      return CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _selected.contains(file.localPath),
                        title: Text(
                          file.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onChanged: _busy
                            ? null
                            : (checked) => setState(() {
                                if (checked == true) {
                                  _selected.add(file.localPath);
                                } else {
                                  _selected.remove(file.localPath);
                                }
                              }),
                      );
                    },
                  ),
                ),
                if (_message != null) Text(_message!),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: _busy ? null : () => Navigator.pop(context),
              child: const Text('Cerrar'),
            ),
            TextButton(
              onPressed: hasSelection && !_busy
                  ? () => _export(files, move: true)
                  : null,
              child: const Text('Mover a…'),
            ),
            FilledButton(
              onPressed: hasSelection && !_busy
                  ? () => _export(files, move: false)
                  : null,
              child: const Text('Copiar a…'),
            ),
          ],
        ),
      );
    },
  );
}
