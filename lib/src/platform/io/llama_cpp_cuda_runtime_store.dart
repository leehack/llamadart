import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;

import '../../backends/llama_cpp/cuda_windows_host.dart';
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
import 'windows_long_path.dart';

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

/// Throws a [FileSystemException] when [directory] cannot be listed.
typedef CudaDirectoryCheck = Future<void> Function(Directory directory);

/// The type of what is at [path], following links.
typedef CudaPathType = Future<FileSystemEntityType> Function(String path);

const String _recordFileName = 'llamadart-runtime.json';
const int _recordSchemaVersion = 1;
const int _maxRecordBytes = 64 * 1024;
const String _stagingMarker = '.staging-';
const String _removingMarker = '.removing-';
final RegExp _leftoverSuffix = RegExp(r'\.(staging|removing)-[^/\\]*$');
// The download manager reports a file system failure as a failed download.
final RegExp _fileSystemFailure = RegExp(
  r'\b(FileSystemException|Path[A-Za-z]*Exception):',
);
final RegExp _osError = RegExp(r'OS Error: .*?, errno = -?\d+');
const Set<int> _renameRefusals = <int>{5, ...windowsFileInUseErrors};
const List<Duration> _renameRetryDelays = <Duration>[
  Duration(milliseconds: 100),
  Duration(milliseconds: 200),
  Duration(milliseconds: 400),
  Duration(milliseconds: 800),
  Duration(milliseconds: 1600),
  Duration(milliseconds: 3200),
];
// Each file comes after the files it imports.
const Map<LlamaCppCudaVariant, List<String>> _runtimeFiles = {
  LlamaCppCudaVariant.cuda12: [
    'cudart64_12.dll',
    'cublaslt64_12.dll',
    'cublas64_12.dll',
    'ggml-cuda.dll',
  ],
};

LlamaCppCudaRuntimeDownload _pinnedDownload(LlamaCppCudaVariant variant) {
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
    sizeInBytes: spec.size,
  );
}

/// The files of a [variant] runtime, in the order a loader must load them.
List<String> cudaRuntimeFileNames(LlamaCppCudaVariant variant) =>
    _runtimeFiles[variant]!;

// cublasLt fails to initialise from a longer path with Windows error 206,
// below the 259 characters Windows itself loads.
const int _maxDllPathLength = 250;

/// Why the [variant] libraries could not load from [directory], or null when
/// every path is short enough.
String? cudaRuntimePathTooLong(String directory, LlamaCppCudaVariant variant) {
  final longest = cudaRuntimeFileNames(
    variant,
  ).map((name) => path.join(directory, name).length).reduce(max);
  return longest <= _maxDllPathLength
      ? null
      : 'The CUDA runtime directory is too long for its libraries to load '
            '($longest characters, limit $_maxDllPathLength, measured with '
            'NVIDIA cublasLt rather than documented). Pass a shorter directory '
            'to LlamaCppCudaRuntimeStore.';
}

/// The complete installation in [directory], or null unless it holds exactly
/// the recorded files at their recorded sizes, none of them links.
/// `isCurrent` compares the record with the pins of [describe], wherever the
/// directory is.
LlamaCppCudaRuntimeInstallation? readCudaRuntimeInstallation(
  String directory, {
  LlamaCppCudaRuntimeDownload Function(LlamaCppCudaVariant variant)? describe,
}) {
  final folder = Directory(directory);
  try {
    final record = _readRecord(folder);
    if (record == null) return null;
    var count = 0;
    var bytes = 0;
    for (final entity in listAnyLengthSync(folder)) {
      final name = path.basename(entity.path);
      if (entity is! File) return null;
      if (name == _recordFileName) continue;
      final size = entity.lengthSync();
      if (record.files[name]?.size != size) return null;
      count += 1;
      bytes += size;
    }
    if (count != record.files.length) return null;
    final download = (describe ?? _pinnedDownload)(record.variant);
    return LlamaCppCudaRuntimeInstallation(
      variant: record.variant,
      nativeTag: record.nativeTag,
      archiveSha256: record.archiveSha256,
      directory: directory,
      sizeInBytes: bytes,
      isCurrent:
          record.nativeTag == download.nativeTag &&
          record.archive == download.archive &&
          record.archiveSha256 == download.sha256,
    );
  } on FileSystemException {
    return null;
  }
}

/// Re-hashes the files of the installation in [directory], blocking the
/// isolate. When one differs from the record, deletes the record so that the
/// next install replaces them, and returns false.
bool checkCudaRuntimeDigests(String directory) {
  final record = _readRecord(Directory(directory));
  if (record == null) return false;
  for (final file in record.files.entries) {
    final output = _DigestSink();
    final input = sha256.startChunkedConversion(output);
    final opened = File(path.join(directory, file.key)).openSync();
    try {
      final buffer = Uint8List(1 << 20);
      for (
        var read = opened.readIntoSync(buffer);
        read > 0;
        read = opened.readIntoSync(buffer)
      ) {
        input.addSlice(buffer, 0, read, false);
      }
    } finally {
      opened.closeSync();
    }
    input.close();
    if ('${output.value}' != file.value.sha256) {
      File(path.join(directory, _recordFileName)).deleteSync();
      return false;
    }
  }
  return true;
}

_Record? _readRecord(Directory directory) {
  final file = File(path.join(directory.path, _recordFileName));
  try {
    if (FileSystemEntity.typeSync(directory.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        FileSystemEntity.typeSync(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        file.lengthSync() > _maxRecordBytes) {
      return null;
    }
    final data = jsonDecode(file.readAsStringSync());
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
      final expected = cudaRuntimeFileNames(variant);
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

typedef _Record = ({
  LlamaCppCudaVariant variant,
  String nativeTag,
  String archive,
  String archiveSha256,
  Map<String, ExtractedFile> files,
});

/// Downloads, verifies and caches the llama.cpp CUDA runtime for Windows x64.
///
/// An app can ship without CUDA, ask its user, [install] the runtime and pass
/// the directory as `ModelParams.cudaRuntimeDir`. Only [install] opens a
/// network connection, and nothing here loads a library. Every method except
/// [describe] throws [LlamaUnsupportedException] on other native hosts; on the
/// Web they all do.
final class LlamaCppCudaRuntimeStore {
  /// Creates a store under [directory], by default
  /// `%LOCALAPPDATA%\llamadart\runtimes`, which apps of one user share.
  LlamaCppCudaRuntimeStore({String? directory}) : this._(directory: directory);

  LlamaCppCudaRuntimeStore._({
    String? directory,
    String? operatingSystem,
    Abi? abi,
    Map<String, String>? environment,
    LlamaCppCudaRuntimeDownload Function(LlamaCppCudaVariant variant)? describe,
    ModelCacheEntryLocker? locker,
    CudaRuntimeExtractor? extract,
    CudaDirectoryRename? rename,
    CudaDirectoryCheck? checkListable,
    CudaPathType? typeOfPath,
    CudaWindowsHost? host,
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
       _checkListable = checkListable ?? _listPlainly,
       _typeOfPath = typeOfPath ?? FileSystemEntity.type,
       _host = host ?? NativeCudaWindowsHost(),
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
  final CudaDirectoryCheck _checkListable;
  final CudaPathType _typeOfPath;
  final CudaWindowsHost _host;
  final List<Duration> _retryDelays;
  final int _maxRetries;

  late final String _rootDirectory = _normalize(
    _directory ?? _defaultDirectory(),
  );

  static String _normalize(String directory) => Platform.isWindows
      ? normalizeWindowsDirectory(directory)
      : path.normalize(path.absolute(directory));

  late final String _runtimesDirectory = path.join(_rootDirectory, 'llama_cpp');

  /// What [install] would download for [variant]. Does no I/O.
  ///
  /// The CUDA runtime files (`cudart`, `cublas`, `cublasLt`) are published by
  /// NVIDIA under the CUDA Toolkit EULA
  /// (https://docs.nvidia.com/cuda/eula/index.html). The app developer is
  /// responsible for accepting those terms and passing them on;
  /// [LlamaCppCudaRuntimeDownload.licenseNotice] says so.
  LlamaCppCudaRuntimeDownload describe(LlamaCppCudaVariant variant) =>
      _describe(variant);

  /// Checks, without downloading, that this process can use [variant]: the
  /// NVIDIA driver, a GPU, that the process is not elevated, the length of the
  /// cache directory and, unless it is already installed, the free disk space.
  /// [install] checks the same before it downloads.
  ///
  /// Throws [LlamaUnsupportedException] naming what the host lacks, or
  /// [LlamaCppCudaRuntimeException] when the directory is too long or the disk
  /// too full. It does not
  /// check the Visual C++ runtime, or that the app's core is the pinned one.
  Future<void> checkHost(LlamaCppCudaVariant variant) async {
    _requireWindowsX64();
    _requireUsableHost(variant);
    final download = describe(variant);
    final target = _installationDirectory(download);
    _requireLoadablePath(target, variant);
    await _guardStorage(() async {
      if (await _readCurrent(target) != null) return;
      await _requireDiskSpace(download, target);
    });
  }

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
  /// It also deletes what interrupted installs and removals left behind.
  ///
  /// Before downloading it makes the checks of [checkHost], with the same
  /// exceptions. An installation that [find] returns is returned unchecked.
  ///
  /// Cancelling [cancelToken] throws [LlamaStateException]; a later call
  /// resumes the download. What [onProgress] throws passes through. Other
  /// failures throw [LlamaCppCudaRuntimeException].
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
    _requireLoadablePath(target, variant);
    final manager = DefaultModelDownloadManager(
      defaultCacheDirectory: _downloadsDirectory,
    );
    final source = _source(download);
    final downloadEntry = _downloadEntry(source);
    final report = onProgress == null
        ? null
        : (LlamaCppCudaRuntimeProgress progress) {
            try {
              onProgress(progress);
            } catch (error, stackTrace) {
              throw _CallerFailure(error, stackTrace);
            }
          };
    try {
      return await _guardStorage(() async {
        await target.parent.create(recursive: true);
        final lock = await _locker(
          '${target.path}.lock',
          throwIfCancelled: throwIfCancelled,
        );
        Future<LlamaCppCudaRuntimeInstallation> publish() async {
          if (lock != null) {
            await _deleteLeftovers(target);
            await _sweepLeftovers(held: target);
          }
          final installed = await _readCurrent(target);
          if (installed != null) {
            // A process that stopped after publishing left its archive.
            if (lock != null) await _tryDelete(downloadEntry);
            return installed;
          }
          _requireUsableHost(variant);
          if (await _type(target.path) != FileSystemEntityType.notFound) {
            await _discard(target);
          }
          await _requireDiskSpace(download, target);
          await _requireListable(downloadEntry);

          final archive = await _fetch(
            manager,
            source,
            download,
            report,
            cancelToken,
          );
          try {
            await _extractInto(
              target,
              archive,
              download,
              report,
              throwIfCancelled,
            );
          } on FormatException catch (error) {
            await _tryDelete(downloadEntry);
            throw LlamaCppCudaRuntimeException(
              'The CUDA runtime archive is not the expected one.',
              reason: LlamaCppCudaRuntimeFailure.invalidArchive,
              details: error.message,
            );
          }
          await _tryDelete(downloadEntry);
          final extracted = await _readCurrent(target);
          if (extracted == null) {
            throw _storage(
              'The extracted CUDA runtime changed while it was installed.',
            );
          }
          return extracted;
        }

        // Without a lock another process can finish first and delete the
        // download this one is still using.
        Future<LlamaCppCudaRuntimeInstallation> publishedByAnother(
          Object error,
          StackTrace stackTrace,
        ) async =>
            await _readCurrent(target) ??
            Error.throwWithStackTrace(error, stackTrace);

        try {
          return await publish();
        } on LlamaCppCudaRuntimeException catch (error, stackTrace) {
          return await publishedByAnother(error, stackTrace);
        } on FileSystemException catch (error, stackTrace) {
          return await publishedByAnother(error, stackTrace);
        } finally {
          await lock?.release();
        }
      });
    } on _CallerFailure catch (failure) {
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    }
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
      final record = _readRecord(directory);
      if (record == null || !await _matchesDigests(directory, record)) {
        throw LlamaCppCudaRuntimeException(
          'The CUDA runtime does not match its record. Remove it and install '
          'it again.',
          reason: LlamaCppCudaRuntimeFailure.digestMismatch,
        );
      }
    });
  }

  /// Deletes [installation] and what an interrupted removal of it left,
  /// doing nothing when both are already gone. Throws
  /// [LlamaCppCudaRuntimeException] while it is being installed or a process
  /// has one of its files open or loaded.
  Future<void> remove(LlamaCppCudaRuntimeInstallation installation) async {
    _requireWindowsX64();
    final directory = await _confined(installation);
    await _guardStorage(() async {
      if (!await directory.parent.exists()) return;
      final lock = await _locker(
        '${directory.path}.lock',
        throwIfCancelled: () => throw _inUse(directory),
      );
      try {
        if (await _type(directory.path) != FileSystemEntityType.notFound) {
          await _discard(directory);
        }
        if (lock != null) {
          if (!await _deleteLeftovers(directory)) throw _inUse(directory);
          await _sweepLeftovers(held: directory);
        }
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

  String get _downloadsDirectory => path.join(_rootDirectory, 'downloads');

  // The short file name keeps Windows paths under the cache short.
  ModelSource _source(LlamaCppCudaRuntimeDownload download) => ModelSource.url(
    download.url,
    fileName: '${download.sha256.substring(0, 16)}.tar.gz',
  );

  Directory _downloadEntry(ModelSource source) =>
      Directory(path.join(_downloadsDirectory, source.cacheDirectoryName));

  void _requireLoadablePath(Directory target, LlamaCppCudaVariant variant) {
    final tooLong = cudaRuntimePathTooLong(target.path, variant);
    if (tooLong != null) throw _storage(tooLong);
  }

  /// Throws [LlamaUnsupportedException] unless this process could load
  /// [variant].
  void _requireUsableHost(LlamaCppCudaVariant variant) {
    requireUnelevated(_host);
    requireCudaGpu(_host, variant);
  }

  /// Refuses a disk without 2.5 times the archive's size: installing peaks
  /// near 2.3 times, the archive and its files together.
  Future<void> _requireDiskSpace(
    LlamaCppCudaRuntimeDownload download,
    Directory target,
  ) async {
    var existing = _rootDirectory;
    var type = await _typeOfPath(existing);
    while (type == FileSystemEntityType.notFound &&
        path.dirname(existing) != existing) {
      existing = path.dirname(existing);
      type = await _typeOfPath(existing);
    }
    if (type != FileSystemEntityType.directory) {
      throw _storage(
        'The CUDA runtime cache cannot be created: its drive or share does not '
        'exist, or a file is in its path.',
      );
    }
    final free = _host.freeDiskBytes(existing);
    if (free == null) return;
    // What an interrupted install holds is reused or deleted.
    var held = await _sizeOf(_downloadEntry(_source(download)));
    held += await _sizeOf(target);
    for (final directory in await _directories(target.parent)) {
      if (_isLeftover(directory.path) &&
          directory.path.replaceFirst(_leftoverSuffix, '') == target.path) {
        held += await _sizeOf(directory);
      }
    }
    final needed = download.sizeInBytes * 5 ~/ 2 - held;
    if (free < needed) {
      int mebibytes(int bytes) => (bytes / (1 << 20)).ceil();
      throw _storage(
        'Not enough free disk space for the CUDA runtime: installing it needs '
        '${mebibytes(needed)} MiB, and the drive of the cache has '
        '${free >> 20} MiB free.',
      );
    }
  }

  static Future<int> _sizeOf(Directory directory) async {
    if (!await directory.exists()) return 0;
    var bytes = 0;
    await for (final entity in listAnyLength(directory)) {
      if (entity is File) bytes += await entity.length();
    }
    return bytes;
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
      throw _storage('Cannot use the CUDA runtime download directory.');
    } on LlamaModelException catch (error) {
      final from = sourceUrlDisplay('${download.url}');
      if (error.message.startsWith('Checksum mismatch')) {
        throw LlamaCppCudaRuntimeException(
          'The CUDA runtime downloaded from $from has the wrong SHA-256.',
          reason: LlamaCppCudaRuntimeFailure.digestMismatch,
        );
      }
      final details = '${error.details}';
      if (error.message.startsWith('Cannot create the model cache directory') ||
          _fileSystemFailure.hasMatch(details)) {
        throw _storage(
          'Cannot write the CUDA runtime download.',
          details: _osError.firstMatch(details)?[0],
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
        expectedNames: cudaRuntimeFileNames(download.variant).toSet(),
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
    await for (final entity in listAnyLength(directory)) {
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

  /// Deletes what interrupted installs and removals of [target] left, and
  /// returns whether all of it is gone. Call it only while holding the entry
  /// lock.
  Future<bool> _deleteLeftovers(Directory target) async {
    var deleted = true;
    for (final directory in await _directories(target.parent)) {
      if (_isLeftover(directory.path) &&
          directory.path.replaceFirst(_leftoverSuffix, '') == target.path) {
        deleted = await _tryDelete(directory) && deleted;
      }
    }
    return deleted;
  }

  /// [_deleteLeftovers] for every other entry, of any package version, that
  /// no one holds the lock of. [held] is the entry this caller has locked.
  Future<void> _sweepLeftovers({required Directory held}) async {
    try {
      for (final tag in await _directories(Directory(_runtimesDirectory))) {
        final entries = {
          for (final directory in await _directories(tag))
            if (_isLeftover(directory.path))
              directory.path.replaceFirst(_leftoverSuffix, ''),
        }..remove(held.path);
        for (final entry in entries) {
          final ModelCacheEntryLock? lock;
          try {
            lock = await _locker(
              '$entry.lock',
              throwIfCancelled: () => throw const _EntryBusy(),
            );
          } on _EntryBusy {
            continue;
          }
          if (lock == null) continue;
          try {
            await _deleteLeftovers(Directory(entry));
          } finally {
            await lock.release();
          }
        }
      }
    } on FileSystemException {
      // Another entry's leftovers must not fail this operation.
    }
  }

  /// Creates [directory], which the download manager lists, and refuses it
  /// before downloading when the system cannot.
  Future<void> _requireListable(Directory directory) async {
    await directory.create(recursive: true);
    try {
      await _checkListable(directory);
    } on FileSystemException catch (error) {
      throw _storage(
        'Cannot list the CUDA runtime download directory.',
        details: error.osError?.message,
      );
    }
  }

  Future<LlamaCppCudaRuntimeInstallation?> _readCurrent(
    Directory directory,
  ) async {
    final installation = await _read(directory);
    return installation != null && installation.isCurrent ? installation : null;
  }

  Future<LlamaCppCudaRuntimeInstallation?> _read(Directory directory) async {
    final found = readCudaRuntimeInstallation(
      directory.path,
      describe: describe,
    );
    if (found == null) return null;
    return LlamaCppCudaRuntimeInstallation(
      variant: found.variant,
      nativeTag: found.nativeTag,
      archiveSha256: found.archiveSha256,
      directory: found.directory,
      sizeInBytes: found.sizeInBytes,
      isCurrent:
          found.isCurrent &&
          path.equals(
            directory.path,
            _installationDirectory(describe(found.variant)).path,
          ),
    );
  }

  static Future<List<Directory>> _directories(Directory parent) async {
    if (!await parent.exists()) return const [];
    return [
      await for (final entity in listAnyLength(parent))
        if (entity is Directory) entity,
    ];
  }

  static Future<bool> _tryDelete(Directory directory) async {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
      return true;
    } on FileSystemException {
      // A later install deletes it.
      return false;
    }
  }

  static Future<T> _guardStorage<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FileSystemException catch (error) {
      throw _storage(
        'Cannot read or write the CUDA runtime cache.',
        // The message of a failed rename names the local path.
        details: error.osError?.toString(),
      );
    }
  }

  static Future<FileSystemEntityType> _type(String entity) =>
      FileSystemEntity.type(entity, followLinks: false);

  static bool _isLeftover(String directory) =>
      _leftoverSuffix.hasMatch(directory);

  static Future<void> _listPlainly(Directory directory) =>
      directory.list(followLinks: false).drain<void>();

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

  static LlamaCppCudaRuntimeException _storage(
    String message, {
    Object? details,
  }) => LlamaCppCudaRuntimeException(
    message,
    reason: LlamaCppCudaRuntimeFailure.storage,
    details: details,
  );

  static LlamaCppCudaRuntimeException _inUse(
    Directory directory, {
    Object? details,
  }) => LlamaCppCudaRuntimeException(
    'The CUDA runtime at ${directory.path} is in use.',
    reason: LlamaCppCudaRuntimeFailure.inUse,
    details: details,
  );
}

/// A store with its host, pins and file system operations replaced.
@visibleForTesting
LlamaCppCudaRuntimeStore createCudaRuntimeStoreForTesting({
  String? directory,
  String? operatingSystem,
  Abi? abi,
  Map<String, String>? environment,
  LlamaCppCudaRuntimeDownload Function(LlamaCppCudaVariant variant)? describe,
  ModelCacheEntryLocker? locker,
  CudaRuntimeExtractor? extract,
  CudaDirectoryRename? rename,
  CudaDirectoryCheck? checkListable,
  CudaPathType? typeOfPath,
  CudaWindowsHost? host,
  List<Duration> renameRetryDelays = _renameRetryDelays,
  int maxRetries = 3,
}) => LlamaCppCudaRuntimeStore._(
  directory: directory,
  operatingSystem: operatingSystem,
  abi: abi,
  environment: environment,
  describe: describe,
  locker: locker,
  extract: extract,
  rename: rename,
  checkListable: checkListable,
  typeOfPath: typeOfPath,
  host: host,
  renameRetryDelays: renameRetryDelays,
  maxRetries: maxRetries,
);

/// The absolute cache root of [store].
@visibleForTesting
String cudaRuntimeStoreRoot(LlamaCppCudaRuntimeStore store) =>
    store._rootDirectory;

final class _DigestSink implements Sink<Digest> {
  late final Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Carries what a progress callback threw past the handlers for this
/// package's own failures.
final class _CallerFailure implements Exception {
  _CallerFailure(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}

final class _EntryBusy implements Exception {
  const _EntryBusy();
}
