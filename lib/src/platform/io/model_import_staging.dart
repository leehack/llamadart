import 'dart:io';

import 'package:path/path.dart' as path;

import 'windows_delete_refusal.dart';

/// Cache-local directory for copies awaiting an import rename.
const modelImportStagingDirectoryName = '.staging';
final _importCopyName = RegExp(r'^[0-9a-f]{16}\.import$');

/// Finds the staging directory without creating it.
Directory modelImportStagingDirectory(Directory root) =>
    Directory(path.join(root.path, modelImportStagingDirectoryName));

/// Removes only abandoned staging copies. A writer normally refreshes the
/// file mtime as it copies, and a finished import can still be awaiting commit.
/// Model expiry and cache clearing use the same independent grace period.
Future<void> sweepAbandonedModelImports(
  Directory root, {
  bool bestEffort = false,
  File? exceptFile,
}) async {
  final staging = modelImportStagingDirectory(root);
  final cutoff = DateTime.now().subtract(const Duration(days: 1));
  var removed = false;
  try {
    if (await FileSystemEntity.type(staging.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    await for (final entity in staging.list(followLinks: false)) {
      if (entity is! File ||
          !_importCopyName.hasMatch(path.basename(entity.path)) ||
          !(await entity.stat()).modified.isBefore(cutoff)) {
        continue;
      }
      try {
        if (exceptFile != null &&
            await FileSystemEntity.identical(entity.path, exceptFile.path)) {
          continue;
        }
        await entity.delete();
        removed = true;
      } on PathNotFoundException {
        // The owner committed or drained the copy before the sweep.
      } on FileSystemException catch (error) {
        if (!bestEffort &&
            (!Platform.isWindows ||
                !windowsFileInUseErrors.contains(error.osError?.errorCode))) {
          rethrow;
        }
      }
    }
  } on PathNotFoundException {
    return;
  } on FileSystemException {
    if (!bestEffort) rethrow;
  }
  if (removed) await removeEmptyModelImportStaging(staging);
}

/// Removes an empty staging directory without disturbing a concurrent writer.
Future<void> removeEmptyModelImportStaging(Directory staging) async {
  try {
    await staging.delete();
  } on FileSystemException {
    // Another import may still have a copy here.
  }
}
