import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/core/models/model_source.dart';
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';
import 'package:llamadart/src/platform/io/model_download_manager_io.dart';

/// Downloads `<url>` as `<file name>` into `<cache root>` with a fresh
/// [DefaultModelDownloadManager] and prints one JSON line with the returned
/// entry's byte count and the SHA-256 of its file at the moment it returned.
///
/// An optional byte threshold emits a progress event once the child receives it.
Future<void> main(List<String> args) async {
  if (args.length > 4 && args[4] == 'lockless') {
    modelCacheEntryLocker = (path, {required throwIfCancelled}) async => null;
  }
  final manager = DefaultModelDownloadManager(defaultCacheDirectory: args[0]);
  final source = ModelSource.url(Uri.parse(args[1]), fileName: args[2]);
  stdout.writeln(jsonEncode(<String, Object?>{'event': 'started'}));
  final progressAt = args.length > 3 ? int.parse(args[3]) : null;
  var reported = false;
  final entry = await manager.ensureModel(
    source,
    onProgress: progressAt == null
        ? null
        : (progress) {
            if (!reported && progress.receivedBytes >= progressAt) {
              reported = true;
              stdout.writeln(
                jsonEncode(<String, Object?>{'event': 'progress'}),
              );
            }
          },
  );
  final bytes = await File(entry.filePath).readAsBytes();
  stdout.writeln(
    jsonEncode(<String, Object?>{
      'event': 'done',
      'bytes': entry.bytes,
      'fileBytes': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
    }),
  );
}
