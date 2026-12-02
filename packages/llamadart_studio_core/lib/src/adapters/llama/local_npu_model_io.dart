import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as path;

/// Whether the app has a staged model at [modelPath].
Future<bool> localNpuModelExists(String modelPath) => File(modelPath).exists();

/// Removes the app's private model copy.
Future<void> removeLocalNpuModel(String modelPath) async {
  final file = File(modelPath);
  if (await file.exists()) await file.delete();
}

/// Verifies a private copy before replacing the installed model.
Future<void> stageLocalNpuModel(
  String source,
  String destination,
  int expectedSize,
  Future<void> Function(String path) verify,
) async {
  try {
    final file = File(source);
    if (await FileSystemEntity.type(source) != FileSystemEntityType.file ||
        await file.length() != expectedSize) {
      throw LlamaUnsupportedException(
        'Select the original MediaTek MT6989 model file with the pinned size.',
      );
    }
    final parent = await File(destination).parent.create(recursive: true);
    final staging = await parent.createTemp('.import-');
    try {
      final copy = await file.copy(
        path.join(staging.path, path.basename(destination)),
      );
      await verify(copy.path);
      await copy.rename(destination);
    } finally {
      await staging.delete(recursive: true);
    }
  } on FileSystemException {
    throw LlamaUnsupportedException(
      'Studio could not import the MediaTek model. Check the file and free space.',
    );
  }
}
