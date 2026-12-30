import 'dart:io';

import 'package:path/path.dart' as path;

import '../../core/exceptions.dart';
import '../../core/models/model_load_options.dart';
import 'model_cache_read_lease.dart';
import 'model_file_sha256.dart';
import 'windows_delete_refusal.dart';

/// Identifies a cooperating publication even when two files have identical
/// timestamps. Unwritable lock directories fall back to file attributes.
File cachedFilePublication(File file) {
  final entry = path.dirname(file.path);
  // Keep this outside the entry so it cannot affect age or partial-file
  // cleanup, and use a short name even for a maximum-length model filename.
  final key = cacheEntryRecordKey(entry);
  return File(path.join(path.dirname(entry), '.locks', '$key.publication'));
}

/// File attributes and publication observed together under an entry lock.
final class CachedFileSnapshot {
  CachedFileSnapshot._(this.file, this.stat, this._publication);

  /// Path named by the cache entry.
  final File file;

  /// Attributes at the time the entry was inspected.
  final FileStat stat;
  final String? _publication;

  /// Capture the starting snapshot under the entry lock, so a writer cannot
  /// have recorded its publication identifier but not yet renamed its file.
  static Future<CachedFileSnapshot?> read(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) return null;
    final publication = cachedFilePublication(file);
    String? version;
    try {
      switch (await FileSystemEntity.type(
        publication.path,
        followLinks: false,
      )) {
        case FileSystemEntityType.notFound:
          break;
        case FileSystemEntityType.file:
          if (await publication.length() == 32) {
            version = await publication.readAsString();
            if (version.length == 32) break;
          }
          throw const FileSystemException(
            'Invalid model cache publication record.',
          );
        default:
          throw const FileSystemException(
            'Invalid model cache publication record.',
          );
      }
    } on PathNotFoundException {
      return null;
    }
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    return CachedFileSnapshot._(file, stat, version);
  }

  /// Whether both observations refer to the same unchanged publication.
  bool matches(CachedFileSnapshot? other) =>
      other != null &&
      file.path == other.file.path &&
      stat.type == other.stat.type &&
      stat.size == other.stat.size &&
      stat.modified == other.stat.modified &&
      stat.changed == other.stat.changed &&
      _publication == other._publication;

  /// Rechecks the snapshot before or after hashing, or before using its digest.
  Future<FileStat?> unchangedStat(File file) async {
    if (file.path != this.file.path) return null;
    final current = await read(file);
    return matches(current) ? current!.stat : null;
  }
}

/// The digest or stable read failure for a particular cache snapshot.
final class VerifiedCachedFile {
  VerifiedCachedFile._(this.snapshot, this._sha256, this._readError);

  /// Snapshot the verification applies to.
  final CachedFileSnapshot snapshot;
  final String? _sha256;
  final FileSystemException? _readError;

  /// An untouched file may use the digest or surface the original read error.
  bool get hasOutcome => _sha256 != null || _readError != null;

  /// The verified digest. Rethrows a read error after the caller rechecks the file.
  String get sha256 {
    if (_readError case final error?) throw error;
    return _sha256!;
  }
}

/// A snapshot with either a lease or a result computed under the entry lock.
typedef CachedFileVerificationRequest = ({
  CachedFileSnapshot snapshot,
  CachedModelReadLease? lease,
  VerifiedCachedFile? lockedResult,
});

/// Unwinds file locks so the caller can hash a pinned cache candidate.
final class CachedFileNeedsLockFreeVerification implements Exception {
  /// Starts another attempt, using [request] when the entry lock was held.
  CachedFileNeedsLockFreeVerification(this.file, {this.request});

  /// The candidate that needs verification.
  final File file;

  /// Starting snapshot and lease if core already inspected the entry.
  final CachedFileVerificationRequest? request;
}

/// Reads only the selected snapshot and checks it again after hashing.
Future<VerifiedCachedFile> verifyCachedFile(
  CachedFileSnapshot snapshot, {
  ModelDownloadCancelToken? cancelToken,
}) async {
  final file = snapshot.file;
  if (await snapshot.unchangedStat(file) == null) {
    return VerifiedCachedFile._(snapshot, null, null);
  }
  final String digest;
  try {
    digest = await modelDownloadFileSha256(file, cancelToken: cancelToken);
  } on FileSystemException catch (error) {
    if ((Platform.isWindows &&
            windowsFileInUseErrors.contains(error.osError?.errorCode)) ||
        await snapshot.unchangedStat(file) == null) {
      return VerifiedCachedFile._(snapshot, null, null);
    }
    return VerifiedCachedFile._(snapshot, null, error);
  }
  if (await snapshot.unchangedStat(file) == null) {
    return VerifiedCachedFile._(snapshot, null, null);
  }
  return VerifiedCachedFile._(snapshot, digest, null);
}

/// Retries a cache operation after releasing its locks to verify a candidate.
Future<T> withCachedFileVerification<T>(
  Future<T> Function(VerifiedCachedFile?) attempt, {
  Future<CachedFileVerificationRequest?> Function(File)? takeSnapshot,
  ModelDownloadCancelToken? cancelToken,
  required String changedMessage,
}) async {
  VerifiedCachedFile? verified;
  CachedModelReadLease? lease;
  const maxVerifications = 4;
  try {
    for (var round = 0; ; round++) {
      if (cancelToken?.isCancelled ?? false) {
        throw LlamaStateException('Model download was cancelled.');
      }
      try {
        try {
          return await attempt(verified);
        } finally {
          await lease?.dispose();
          lease = null;
        }
      } on CachedFileNeedsLockFreeVerification catch (need) {
        if (round == maxVerifications) {
          await need.request?.lease?.dispose();
          throw LlamaModelException(changedMessage);
        }
        final request = need.request ?? await takeSnapshot?.call(need.file);
        lease = request?.lease;
        lease?.startRenewing();
        verified = request == null
            ? null
            : request.lockedResult ??
                  await verifyCachedFile(
                    request.snapshot,
                    cancelToken: cancelToken,
                  );
        // Windows publishers hold the entry lock while waiting for readers.
        if (modelCacheWaitsForReaders) {
          await lease?.dispose();
          lease = null;
        }
      }
    }
  } finally {
    await lease?.dispose();
  }
}
