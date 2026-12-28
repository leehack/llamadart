import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;

import '../../core/exceptions.dart';
import '../../core/models/model_load_options.dart';
import '../../core/models/model_source.dart';
import '../../core/runtime/llama_cpp_cuda_runtime.dart';
import '../../core/url_redaction.dart';
import '../../hook/native_release_pins.dart';
import 'model_cache_entry_lock.dart';
import 'model_download_manager_io.dart';
import 'model_file_sha256.dart';
import 'strict_tar_gz_reader.dart';
import 'windows_delete_refusal.dart';

/// Signature of [extractFlatTarGz].
typedef CudaRuntimeExtractor =
    Future<Map<String, ExtractedFile>> Function({
      required File archive,
      required Directory destination,
      required Set<String> expectedNames,
      void Function(int compressedBytes)? onBytes,
      void Function()? throwIfCancelled,
    });

/// Renames [directory] to [newPath].
typedef CudaDirectoryRename =
    Future<void> Function(Directory directory, String newPath);

const String _recordFileName = 'llamadart-runtime.json';
const int _recordSchemaVersion = 1;
const int _maxRecordBytes = 64 * 1024;
const String _stagingMarker = '.staging-';
const String _removingMarker = '.removing-';
const Set<int> _renameRefusals = <int>{5, ...windowsFileInUseErrors};
const List<Duration> _renameRetryDelays = <Duration>[
  Duration(milliseconds: 100),
  Duration(milliseconds: 200),
  Duration(milliseconds: 400),
  Duration(milliseconds: 800),
  Duration(milliseconds: 1600),
  Duration(milliseconds: 3200),
];
const Map<LlamaCppCudaVariant, Set<String>> _runtimeFiles = {
  LlamaCppCudaVariant.cuda12: {
    'ggml-cuda.dll',
    'cudart64_12.dll',
    'cublas64_12.dll',
    'cublaslt64_12.dll',
  },
};

typedef _Record = ({
  LlamaCppCudaVariant variant,
  String nativeTag,
  String archive,
  String archiveSha256,
  Map<String, ExtractedFile> files,
});

/// Downloads, verifies and caches the llama.cpp CUDA runtime for Windows x64.
///
/// Only [install] opens a network connection. Nothing here loads a library.
/// Every method except [describe] throws [LlamaUnsupportedException] on other
/// hosts.
final class LlamaCppCudaRuntimeStore {
  /// Creates a store under [directory], by default
  /// `%LOCALAPPDATA%\llamadart\runtimes`, which apps of one user share.
  LlamaCppCudaRuntimeStore({String? directory})
    : this.forTesting(directory: directory);

  /// Creates a store with its host, pins and file system operations replaced.
  @visibleForTesting
  LlamaCppCudaRuntimeStore.forTesting({
    String? directory,
    String? operatingSystem,
    Abi? abi,
    Map<String, String>? environment,
    LlamaCppCudaRuntimeDownload Function(LlamaCppCudaVariant variant)? describe,
    ModelCacheEntryLocker? locker,
    CudaRuntimeExtractor? extract,
    CudaDirectoryRename? rename,
    List<Duration> renameRetryDelays = _renameRetryDelays,
    int maxRetries = 3,
  }) : _directory = directory,
       _operatingSystem = operatingSystem ?? Platform.operatingSystem,
       _abi = abi ?? Abi.current(),
       _environment = environment ?? Platform.environment,
       _describe = describe ?? _pinnedDownload,
       _locker = locker ?? modelCacheEntryLocker,
       _extract = extract ?? extractFlatTarGz,
       _rename = rename ?? _renameDirectory,
       _retryDelays = renameRetryDelays,
       _maxRetries = maxRetries;

  final String? _directory;
  final String _operatingSystem;
  final Abi _abi;
  final Map<String, String> _environment;
  final LlamaCppCudaRuntimeDownload Function(LlamaCppCudaVariant) _describe;
  final ModelCacheEntryLocker _locker;
  final CudaRuntimeExtractor _extract;
  final CudaDirectoryRename _rename;
  final List<Duration> _retryDelays;
  final int _maxRetries;

  /// The absolute cache root.
  @visibleForTesting
  late final String rootDirectory = path.normalize(
    path.absolute(_directory ?? _defaultDirectory()),
  );

  late final String _runtimesDirectory = path.join(rootDirectory, 'llama_cpp');

  /// What [install] would download for [variant]. Does no I/O.
  LlamaCppCudaRuntimeDownload describe(LlamaCppCudaVariant variant) =>
      _describe(variant);

  /// The complete installation of the pinned [variant], or null. Opens no
  /// connection and compares file names and sizes, not contents.
  Future<LlamaCppCudaRuntimeInstallation?> find(
    LlamaCppCudaVariant variant,
  ) async {
    _requireWindowsX64();
    final download = describe(variant);
    return _readCurrent(_installationDirectory(download));
  }

  /// Returns the installation of [variant], downloading it first when [find]
  /// would return null. Call it only with the user's consent: the archive is
  /// several hundred megabytes of NVIDIA and llama.cpp libraries.
  ///
  /// Cancelling [cancelToken] throws [LlamaStateException]; a later call
  /// resumes the download. Other failures throw
  /// [LlamaCppCudaRuntimeException].
  Future<LlamaCppCudaRuntimeInstallation> install(
    LlamaCppCudaVariant variant, {
    void Function(LlamaCppCudaRuntimeProgress progress)? onProgress,
    ModelDownloadCancelToken? cancelToken,
  }) async {
    _requireWindowsX64();
    void throwIfCancelled() {
      if (cancelToken?.isCancelled ?? false) throw _cancelled();
    }

    throwIfCancelled();
    final download = describe(variant);
    final target = _installationDirectory(download);
    return _guardStorage(() async {
      await target.parent.create(recursive: true);
      final lock = await _locker(
        '${target.path}.lock',
        throwIfCancelled: throwIfCancelled,
      );
      try {
        final installed = await _readCurrent(target);
        if (installed != null) return installed;
        if (lock != null) await _deleteLeftovers(target);
        if (await _type(target.path) != FileSystemEntityType.notFound) {
          await _discard(target);
        }

        final downloads = path.join(rootDirectory, 'downloads');
        // The download manager reports an unusable directory as a failed
        // download.
        await Directory(downloads).create();
        final manager = DefaultModelDownloadManager(
          defaultCacheDirectory: downloads,
        );
        // The short file name keeps Windows paths under the cache short.
        final source = ModelSource.url(
          download.url,
          fileName: '${download.sha256.substring(0, 16)}.tar.gz',
        );
        final archive = await _fetch(
          manager,
          source,
          download,
          onProgress,
          cancelToken,
        );
        try {
          await _extractInto(
            target,
            archive,
            download,
            onProgress,
            throwIfCancelled,
          );
        } on FormatException catch (error) {
          await _removeArchive(manager, source);
          throw LlamaCppCudaRuntimeException(
            'The CUDA runtime archive is not the expected one.',
            reason: LlamaCppCudaRuntimeFailure.invalidArchive,
            details: error.message,
          );
        }
        await _removeArchive(manager, source);
        final extracted = await _readCurrent(target);
        if (extracted == null) {
          throw LlamaCppCudaRuntimeException(
            'The extracted CUDA runtime changed while it was installed.',
            reason: LlamaCppCudaRuntimeFailure.storage,
          );
        }
        return extracted;
      } finally {
        await lock?.release();
      }
    });
  }

  /// Every complete installation in the cache, including those of other
  /// package versions.
  Future<List<LlamaCppCudaRuntimeInstallation>> list() async {
    _requireWindowsX64();
    final installations = <LlamaCppCudaRuntimeInstallation>[];
    return _guardStorage(() async {
      for (final tag in await _directories(Directory(_runtimesDirectory))) {
        for (final directory in await _directories(tag)) {
          if (_isLeftover(directory.path)) continue;
          final installation = await _read(directory);
          if (installation != null) installations.add(installation);
        }
      }
      installations.sort((a, b) => a.directory.compareTo(b.directory));
      return installations;
    });
  }

  /// Re-hashes every file of [installation] against the digests recorded when
  /// it was extracted. Throws [LlamaCppCudaRuntimeException] on a difference.
  Future<void> verify(LlamaCppCudaRuntimeInstallation installation) async {
    _requireWindowsX64();
    final directory = await _confined(installation);
    await _guardStorage(() async {
      final record = await _readRecord(directory);
      if (record == null || !await _matchesDigests(directory, record)) {
        throw LlamaCppCudaRuntimeException(
          'The CUDA runtime does not match its record. Remove it and install '
          'it again.',
          reason: LlamaCppCudaRuntimeFailure.digestMismatch,
        );
      }
    });
  }

  /// Deletes [installation], doing nothing when it is already gone. Throws
  /// [LlamaCppCudaRuntimeException] while it is being installed or a process
  /// has one of its files open or loaded.
  Future<void> remove(LlamaCppCudaRuntimeInstallation installation) async {
    _requireWindowsX64();
    final directory = await _confined(installation);
    await _guardStorage(() async {
      if (await _type(directory.path) == FileSystemEntityType.notFound) return;
      final lock = await _locker(
        '${directory.path}.lock',
        throwIfCancelled: () => throw _inUse(directory),
      );
      try {
        if (lock != null) await _deleteLeftovers(directory);
        await _discard(directory);
      } finally {
        await lock?.release();
      }
    });
  }

  String _defaultDirectory() {
    String? value(String name) {
      final value = _environment[name];
      return value == null || value.trim().isEmpty ? null : value;
    }

    final profile = value('USERPROFILE');
    final local =
        value('LOCALAPPDATA') ??
        (profile == null ? null : path.join(profile, 'AppData', 'Local'));
    if (local == null) {
      throw LlamaUnsupportedException(
        'No local application data directory: LOCALAPPDATA and USERPROFILE '
        'are unset. Pass directory to LlamaCppCudaRuntimeStore.',
      );
    }
    return path.join(local, 'llamadart', 'runtimes');
  }

  void _requireWindowsX64() {
    if (_operatingSystem != 'windows' || _abi != Abi.windowsX64) {
      throw LlamaUnsupportedException(
        'The downloadable CUDA runtime needs Windows x64; this is '
        '$_operatingSystem ($_abi).',
      );
    }
  }

  Directory _installationDirectory(LlamaCppCudaRuntimeDownload download) =>
      Directory(
        path.join(
          _runtimesDirectory,
          download.nativeTag,
          '${download.archive}-${download.sha256.substring(0, 16)}',
        ),
      );

  /// The directory of [installation], which must be an entry of this store so
  /// that nothing outside it is read or deleted.
  Future<Directory> _confined(
    LlamaCppCudaRuntimeInstallation installation,
  ) async {
    final directory = path.normalize(path.absolute(installation.directory));
    final isEntry =
        path.isWithin(_runtimesDirectory, directory) &&
        path.split(path.relative(directory, from: _runtimesDirectory)).length ==
            2 &&
        !_isLeftover(directory) &&
        await _type(directory) != FileSystemEntityType.link &&
        await _type(path.dirname(directory)) != FileSystemEntityType.link;
    if (!isEntry) {
      throw LlamaArgumentException(
        'The installation is not in this CUDA runtime store.',
        name: 'installation',
      );
    }
    return Directory(directory);
  }

  Future<File> _fetch(
    DefaultModelDownloadManager manager,
    ModelSource source,
    LlamaCppCudaRuntimeDownload download,
    void Function(LlamaCppCudaRuntimeProgress)? onProgress,
    ModelDownloadCancelToken? cancelToken,
  ) async {
    try {
      final entry = await manager.ensureModel(
        source,
        options: ModelLoadOptions(
          sha256: download.sha256,
          cancelToken: cancelToken,
          maxRetries: _maxRetries,
        ),
        onProgress: onProgress == null
            ? null
            : (progress) => onProgress(
                LlamaCppCudaRuntimeProgress(
                  stage: LlamaCppCudaRuntimeStage.downloading,
                  completedBytes: progress.receivedBytes,
                  totalBytes: progress.totalBytes,
                ),
              ),
      );
      return File(entry.filePath);
    } on LlamaStateException {
      if (cancelToken?.isCancelled ?? false) throw _cancelled();
      rethrow;
    } on LlamaModelException catch (error) {
      final from = sourceUrlDisplay('${download.url}');
      if (error.message.startsWith('Checksum mismatch')) {
        throw LlamaCppCudaRuntimeException(
          'The CUDA runtime downloaded from $from has the wrong SHA-256.',
          reason: LlamaCppCudaRuntimeFailure.digestMismatch,
        );
      }
      throw LlamaCppCudaRuntimeException(
        'Cannot download the CUDA runtime from $from.',
        reason: LlamaCppCudaRuntimeFailure.network,
        details: error.details,
      );
    }
  }

  Future<void> _extractInto(
    Directory target,
    File archive,
    LlamaCppCudaRuntimeDownload download,
    void Function(LlamaCppCudaRuntimeProgress)? onProgress,
    void Function() throwIfCancelled,
  ) async {
    final staging = Directory('${target.path}$_stagingMarker$pid-${_suffix()}');
    try {
      await staging.create();
      final archiveBytes = await archive.length();
      final files = await _extract(
        archive: archive,
        destination: staging,
        expectedNames: _runtimeFiles[download.variant]!,
        onBytes: onProgress == null
            ? null
            : (bytes) => onProgress(
                LlamaCppCudaRuntimeProgress(
                  stage: LlamaCppCudaRuntimeStage.extracting,
                  completedBytes: bytes,
                  totalBytes: archiveBytes,
                ),
              ),
        throwIfCancelled: throwIfCancelled,
      );
      throwIfCancelled();
      await File(path.join(staging.path, _recordFileName)).writeAsString(
        jsonEncode({
          'schema_version': _recordSchemaVersion,
          'variant': download.variant.name,
          'native_tag': download.nativeTag,
          'archive': download.archive,
          'archive_sha256': download.sha256,
          'files': [
            for (final file in files.entries)
              {
                'name': file.key,
                'size': file.value.size,
                'sha256': file.value.sha256,
              },
          ],
        }),
        flush: true,
      );
      try {
        await _renameWithRetry(staging, target.path);
      } catch (_) {
        // A process that could not lock may have installed it first.
        if (await _readCurrent(target) == null) rethrow;
      }
    } finally {
      await _tryDelete(staging);
    }
  }

  /// Antivirus scanners briefly hold new files open, which makes Windows
  /// refuse to rename their directory.
  Future<void> _renameWithRetry(Directory directory, String newPath) async {
    for (var attempt = 0; ; attempt += 1) {
      try {
        await _rename(directory, newPath);
        return;
      } on FileSystemException catch (error) {
        if (!_renameRefusals.contains(error.osError?.errorCode)) rethrow;
        if (attempt == _retryDelays.length) {
          throw _inUse(directory, details: error.osError?.message);
        }
      }
      await Future<void>.delayed(_retryDelays[attempt]);
    }
  }

  /// Deletes an installation, or leaves it whole when a file is in use.
  Future<void> _discard(Directory directory) async {
    final type = await _type(directory.path);
    if (type == FileSystemEntityType.link) {
      await Link(directory.path).delete();
      return;
    }
    if (type != FileSystemEntityType.directory) {
      await File(directory.path).delete();
      return;
    }
    // Windows deletes the other files of a directory before it refuses a
    // loaded DLL, so look for one first.
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      try {
        await (await entity.open(mode: FileMode.append)).close();
      } on FileSystemException catch (error) {
        if (_renameRefusals.contains(error.osError?.errorCode)) {
          throw _inUse(directory, details: error.osError?.message);
        }
        rethrow;
      }
    }
    final removing = '${directory.path}$_removingMarker${_suffix()}';
    await _renameWithRetry(directory, removing);
    try {
      await Directory(removing).delete(recursive: true);
    } on FileSystemException catch (error) {
      if (!_renameRefusals.contains(error.osError?.errorCode)) rethrow;
      await _renameWithRetry(Directory(removing), directory.path);
      throw _inUse(directory, details: error.osError?.message);
    }
  }

  static Future<bool> _matchesDigests(
    Directory directory,
    _Record record,
  ) async {
    for (final file in record.files.entries) {
      final actual = await modelFileSha256(
        File(path.join(directory.path, file.key)),
      );
      if (actual != file.value.sha256) return false;
    }
    return true;
  }

  /// Deletes what interrupted installs and removals of [target] left. Call it
  /// only while holding the entry lock.
  Future<void> _deleteLeftovers(Directory target) async {
    for (final directory in await _directories(target.parent)) {
      if (directory.path.startsWith('${target.path}$_stagingMarker') ||
          directory.path.startsWith('${target.path}$_removingMarker')) {
        await _tryDelete(directory);
      }
    }
  }

  Future<LlamaCppCudaRuntimeInstallation?> _readCurrent(
    Directory directory,
  ) async {
    final installation = await _read(directory);
    return installation != null && installation.isCurrent ? installation : null;
  }

  /// The installation in [directory], or null unless it holds exactly the
  /// recorded files at their recorded sizes, none of them links.
  Future<LlamaCppCudaRuntimeInstallation?> _read(Directory directory) async {
    try {
      final record = await _readRecord(directory);
      if (record == null) return null;
      var count = 0;
      var bytes = 0;
      await for (final entity in directory.list(followLinks: false)) {
        final name = path.basename(entity.path);
        if (entity is! File) return null;
        if (name == _recordFileName) continue;
        final size = await entity.length();
        if (record.files[name]?.size != size) return null;
        count += 1;
        bytes += size;
      }
      if (count != record.files.length) return null;
      final download = describe(record.variant);
      return LlamaCppCudaRuntimeInstallation(
        variant: record.variant,
        nativeTag: record.nativeTag,
        archiveSha256: record.archiveSha256,
        directory: directory.path,
        sizeInBytes: bytes,
        isCurrent:
            path.equals(
              directory.path,
              _installationDirectory(download).path,
            ) &&
            record.nativeTag == download.nativeTag &&
            record.archive == download.archive &&
            record.archiveSha256 == download.sha256,
      );
    } on FileSystemException {
      return null;
    }
  }

  Future<_Record?> _readRecord(Directory directory) async {
    final file = File(path.join(directory.path, _recordFileName));
    try {
      if (await _type(directory.path) != FileSystemEntityType.directory ||
          await _type(file.path) != FileSystemEntityType.file ||
          await file.length() > _maxRecordBytes) {
        return null;
      }
      final data = jsonDecode(await file.readAsString());
      if (data case {
        'schema_version': _recordSchemaVersion,
        'variant': final String variantName,
        'native_tag': final String nativeTag,
        'archive': final String archive,
        'archive_sha256': final String archiveSha256,
        'files': final List<Object?> entries,
      }) {
        final variant = LlamaCppCudaVariant.values.asNameMap()[variantName];
        if (variant == null) return null;
        final files = <String, ExtractedFile>{};
        for (final entry in entries) {
          if (entry case {
            'name': final String name,
            'size': final int size,
            'sha256': final String sha256,
          }) {
            files[name] = (size: size, sha256: sha256);
          }
        }
        final expected = _runtimeFiles[variant]!;
        if (files.length != expected.length ||
            !files.keys.every(expected.contains)) {
          return null;
        }
        return (
          variant: variant,
          nativeTag: nativeTag,
          archive: archive,
          archiveSha256: archiveSha256,
          files: files,
        );
      }
      return null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<List<Directory>> _directories(Directory parent) async {
    if (!await parent.exists()) return const [];
    return [
      await for (final entity in parent.list(followLinks: false))
        if (entity is Directory) entity,
    ];
  }

  static Future<void> _removeArchive(
    DefaultModelDownloadManager manager,
    ModelSource source,
  ) async {
    try {
      await manager.remove(source.cacheKey);
    } on ModelCacheEntryInUseException {
      // The installation is complete; the next one reuses the archive.
    } on FileSystemException {
      // As above.
    }
  }

  static Future<void> _tryDelete(Directory directory) async {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } on FileSystemException {
      // The next install of this entry deletes it.
    }
  }

  static Future<T> _guardStorage<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FileSystemException catch (error) {
      throw LlamaCppCudaRuntimeException(
        'Cannot read or write the CUDA runtime cache.',
        reason: LlamaCppCudaRuntimeFailure.storage,
        details: '${error.message}: ${error.osError?.message ?? 'no detail'}',
      );
    }
  }

  static Future<FileSystemEntityType> _type(String entity) =>
      FileSystemEntity.type(entity, followLinks: false);

  static bool _isLeftover(String directory) {
    final name = path.basename(directory);
    return name.contains(_stagingMarker) || name.contains(_removingMarker);
  }

  static String _suffix() =>
      Random().nextInt(1 << 32).toRadixString(16).padLeft(8, '0');

  static Future<void> _renameDirectory(
    Directory directory,
    String newPath,
  ) async {
    await directory.rename(newPath);
  }

  static LlamaStateException _cancelled() =>
      LlamaStateException('The CUDA runtime install was cancelled.');

  static LlamaCppCudaRuntimeException _inUse(
    Directory directory, {
    Object? details,
  }) => LlamaCppCudaRuntimeException(
    'The CUDA runtime at ${directory.path} is in use.',
    reason: LlamaCppCudaRuntimeFailure.inUse,
    details: details,
  );

  static LlamaCppCudaRuntimeDownload _pinnedDownload(
    LlamaCppCudaVariant variant,
  ) {
    final spec = llamaCppBackendSidecarSpecs.singleWhere(
      (spec) => spec.archive == 'windows-x64-${variant.name}',
    );
    return LlamaCppCudaRuntimeDownload(
      variant: variant,
      nativeTag: llamaCppTag,
      archive: spec.archive,
      url: Uri.https(
        'github.com',
        '/leehack/llamadart-native/releases/download/$llamaCppTag/'
            'llamadart-native-${spec.archive}-$llamaCppTag.tar.gz',
      ),
      sha256: spec.sha256,
    );
  }
}
