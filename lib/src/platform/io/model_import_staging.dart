import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as path;

import 'windows_delete_refusal.dart';

/// Cache-local directory for copies awaiting an import rename.
const modelImportStagingDirectoryName = '.staging';
final _importCopyName = RegExp(r'^[0-9a-f]{16}\.import$');
const _importGracePeriod = Duration(days: 1);
final _activeCopies = <String>{};
final _clockRandom = Random.secure();

/// Registers the staging name before its file is created. The resolved
/// directory also protects an import from a sweep through another alias.
Future<void Function()> registerActiveModelImportStaging(File file) async {
  final key = path.join(
    await file.parent.resolveSymbolicLinks(),
    path.basename(file.path),
  );
  _activeCopies.add(key);
  return () => _activeCopies.remove(key);
}

/// The volume clock is sampled only when the host thinks a copy is expired.
Future<DateTime> Function(Directory) modelImportStagingVolumeClock =
    _readVolumeClock;

Future<DateTime> _readVolumeClock(Directory staging) async {
  final suffix = List.generate(
    16,
    (_) => _clockRandom.nextInt(16).toRadixString(16),
  ).join();
  final probe = File(path.join(staging.path, '.clock-$suffix.tmp'));
  await probe.create(exclusive: true);
  try {
    final stat = await probe.stat();
    if (stat.type != FileSystemEntityType.file) {
      throw FileSystemException('Cannot read the model import staging clock.');
    }
    return stat.modified;
  } finally {
    try {
      await probe.delete();
    } on PathNotFoundException {
      // The probe no longer needs cleanup.
    }
  }
}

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
  final hostCutoff = DateTime.now().subtract(_importGracePeriod);
  DateTime? volumeCutoff;
  String? resolvedStaging;
  var removed = false;
  try {
    if (await FileSystemEntity.type(staging.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    await for (final entity in staging.list(followLinks: false)) {
      if (entity is! File ||
          !_importCopyName.hasMatch(path.basename(entity.path)) ||
          !(await entity.stat()).modified.isBefore(hostCutoff)) {
        continue;
      }
      try {
        volumeCutoff ??= (await modelImportStagingVolumeClock(
          staging,
        )).subtract(_importGracePeriod);
        if (_activeCopies.isNotEmpty) {
          resolvedStaging ??= await staging.resolveSymbolicLinks();
          if (_activeCopies.contains(
            path.join(resolvedStaging, path.basename(entity.path)),
          )) {
            continue;
          }
        }
        if (exceptFile != null &&
            await FileSystemEntity.identical(entity.path, exceptFile.path)) {
          continue;
        }
        if (await FileSystemEntity.type(entity.path, followLinks: false) !=
                FileSystemEntityType.file ||
            !(await entity.stat()).modified.isBefore(volumeCutoff)) {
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
