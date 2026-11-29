import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as path;

/// Reads the default manager's shared resume point after an attempt settles.
Future<int> readModelPartialBytes(
  ModelDownloadManager manager,
  ModelSource source,
) async {
  if (manager is! DefaultModelDownloadManager) return 0;
  // The manager moves the attempt file here before returning the failure.
  final partial = path.join(
    manager.defaultCacheDirectory,
    source.cacheDirectoryName,
    '${source.fileName}.part',
  );
  final stat = await FileStat.stat(partial);
  return stat.type == FileSystemEntityType.file ? stat.size : 0;
}
