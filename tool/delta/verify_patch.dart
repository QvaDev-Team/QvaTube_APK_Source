import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:qvatube_apk/core/update/bspatch.dart';

/// Verifica en CI la reconstrucción con el mismo código que usa Android.
void main(List<String> args) {
  final source = File(args[0]).readAsBytesSync();
  final patch = File(args[1]).readAsBytesSync();
  final rebuilt = bspatch(source, patch);
  if (sha256.convert(rebuilt).toString() != args[2]) {
    throw StateError('El parche no reconstruye la APK de destino');
  }
  stdout.writeln(
    'APK reconstruida con Dart desde ${args[0].split('/').last} · ${patch.length} bytes de parche',
  );
}
