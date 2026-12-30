import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart'
    hide DefaultModelDownloadManager, PreparedModelImport;
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_cache_verification.dart';
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_download_manager_io.dart'
    show
        DefaultModelDownloadManager,
        ModelCacheVerificationAccess,
        PreparedModelImport;
// ModelStore and core share the same on-disk import staging layout.
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_import_staging.dart';
import 'package:path/path.dart' as p;

import 'background_transfer.dart';
import 'entry_id.dart';
import 'model_store_entry.dart';
import 'store_lock.dart';
import 'transfer_job.dart';

const int _schemaVersion = 1;
const String _entryFileName = 'entry.json';
const String _referencesDirectoryName = 'refs';
final RegExp _entryIdPattern = RegExp(r'^[0-9a-f]{64}$');
final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');
final RegExp _transientDirectory = RegExp(r'-[0-9a-f]{12}-nocache-[0-9]+$');

/// A model library that every app able to open the same directory shares.
///
/// Files are downloaded, resumed, verified and locked per file by a
/// [DefaultModelDownloadManager] rooted at `<directory>/files`. On top of
/// that, the store keeps each [LlamaModel], model and projector together, as
/// one [ModelStoreEntry], and records which apps reference it under
/// `<directory>/entries`. Cleanup preserves files with references, and
/// digest checks preserve files referenced by another app.
///
/// Store metadata holds cache keys, app ids and timestamps only. Source
/// URLs, tokens and headers are never written to it; the file metadata
/// [DefaultModelDownloadManager] writes redacts URL secrets.
///
/// Use a store from one isolate per process. Its lock excludes other
/// processes but, on Linux, macOS, Android and iOS, not another isolate of the
/// same process, and the store does not detect one: calls from two isolates
/// are not serialized, so a release in one can delete files a concurrent
/// call in the other is about to return.
///
/// Downloads run in the foreground, as with [DefaultModelDownloadManager],
/// unless [open] is given a [BackgroundTransferExecutor].
final class ModelStore implements ModelDownloadManager {
  ModelStore._(
    this.directory,
    this.appId,
    this._executor, {
    required bool allowCredentials,
  }) : _allowCredentials = allowCredentials,
       _files = DefaultModelDownloadManager(
         defaultCacheDirectory: p.join(directory, 'files'),
       ),
       _entriesDirectory = p.join(directory, 'entries'),
       _fileLocksDirectory = p.join(directory, 'file-locks'),
       _lock = StoreLock(p.join(directory, 'store.lock'));

  /// Opens the store in [directory] for the app named [appId], creating the
  /// directory when needed.
  ///
  /// [directory] decides who shares the store: on desktop, a per-user
  /// directory such as one under
  /// [DefaultModelDownloadManager.defaultSharedCacheDirectory]; on Android, a
  /// directory the user granted every participating app; on iOS and macOS, a
  /// directory in an App Group container. [appId] names the app in the
  /// store's references, for example its bundle or application id. Every app
  /// can read the ids of the others.
  ///
  /// With a [backgroundDownloads] executor that is supported, [ensure]
  /// downloads through it and imports the finished file; calling [ensure]
  /// again after a restart adopts or re-attaches to the transfer. The package's
  /// Android executor is `PlatformBackgroundTransferExecutor`, in
  /// `platform_transfers.dart`. A URL with a query (other than `download=true`),
  /// userinfo or a fragment, a bearer token or headers reach the executor only
  /// with [allowCredentials].
  ///
  /// Throws [LlamaArgumentException] when [appId] is blank or contains a
  /// control character, and [LlamaUnsupportedException] when [directory]
  /// cannot be created, written or locked.
  static Future<ModelStore> open({
    required String directory,
    required String appId,
    BackgroundTransferExecutor? backgroundDownloads,
    bool allowCredentials = false,
  }) async {
    if (appId.trim().isEmpty || appId.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw LlamaArgumentException(
        'ModelStore appId must be non-blank and free of control characters.',
        name: 'appId',
      );
    }
    final requested = p.normalize(p.absolute(directory));
    try {
      // Every spelling of the directory, such as one through a symbolic
      // link, must reach the same lock queue.
      final root = await Directory(requested).create(recursive: true);
      final store = ModelStore._(
        await root.resolveSymbolicLinks(),
        appId,
        backgroundDownloads,
        allowCredentials: allowCredentials,
      );
      await Directory(store._entriesDirectory).create();
      await Directory(store._files.defaultCacheDirectory).create();
      await Directory(store._fileLocksDirectory).create();
      await store._lock.run(() async {});
      return store;
    } on FileSystemException catch (error) {
      throw LlamaUnsupportedException(
        'ModelStore needs a writable directory that supports file locks; '
        '$requested is not one (${error.osError?.message ?? error.message}).',
      );
    }
  }

  /// The store's root directory, with symbolic links resolved.
  final String directory;

  /// The app this store handle records references for.
  final String appId;

  final BackgroundTransferExecutor? _executor;
  final bool _allowCredentials;
  final DefaultModelDownloadManager _files;
  final String _entriesDirectory;
  final String _fileLocksDirectory;
  final StoreLock _lock;

  /// The identifier of the entry that holds [model]'s files.
  ///
  /// Derived from the files' [ModelSource.cacheKey]s, so it is the same in
  /// every app and reveals nothing about the sources.
  static String entryIdFor(LlamaModel model) => modelStoreEntryId(model);

  /// Ensures [model]'s files are in the store and records that this app
  /// references them.
  ///
  /// The reference is recorded before downloading, so no other app deletes
  /// the files while they download or after they are returned. When the call
  /// fails, this app's reference is put back as it was before the call:
  /// dropped if the call created it, kept if the app already held it. Calls
  /// of one app that overlap count as one: the reference stays when any of
  /// them succeeds, and goes back to its state before the first when all
  /// fail. Files and partial downloads stay for a later call to resume, or
  /// for [prune].
  ///
  /// [ModelLoadOptions.sha256] pins the model file. [projectorSha256] pins
  /// the projector file independently. Other [options] apply to both
  /// files. Credentials are never sent to more than one origin, and
  /// [onProgress] reports the model's download, then the projector's.
  ///
  /// Throws [LlamaArgumentException] if [projectorSha256] is malformed or
  /// the model has no projector. A digest conflict or invalid cached file
  /// that another app references throws [LlamaModelException] and keeps the
  /// shared file in place.
  ///
  /// With a background executor, [ModelLoadOptions.cancelToken] also cancels
  /// the transfers, and a throwing [onProgress] the one it was reporting,
  /// unless another call waits for them. A failed transfer throws
  /// [LlamaModelException], and one that [release], [remove], [clear] or the
  /// platform cancels throws [LlamaStateException].
  ///
  /// Throws [LlamaUnsupportedException] for a local [ModelSource.path] file,
  /// [ModelCachePolicy.noCache] or a [ModelLoadOptions.cacheDirectory]: the
  /// store holds remote files in its own directory. Also throws it when a
  /// background transfer would carry credentials without `allowCredentials`.
  Future<ModelStoreEntry> ensure(
    LlamaModel model, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
    String? projectorSha256,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    final projector = model.projector;
    if (projectorSha256 != null &&
        (projector == null || !_sha256Pattern.hasMatch(projectorSha256))) {
      throw LlamaArgumentException(
        'projectorSha256 requires a projector and a 64-character hexadecimal '
        'SHA-256 digest.',
        name: 'projectorSha256',
      );
    }
    final sources = <ModelSource>[model.source, ?projector];
    _checkEnsureArguments(sources, options);
    _throwIfCancelled(options);
    final projectorOptions = _withSha256(options, projectorSha256);
    final id = entryIdFor(model);
    await _lock.run(
      () => _addReference(id, [for (final source in sources) source.cacheKey]),
    );
    final List<ModelCacheEntry> files;
    try {
      final requested = [
        (model.source, options),
        if (projector != null) (projector, projectorOptions),
      ];
      final executor = _executor;
      files =
          executor != null &&
              executor.isSupported &&
              options.cachePolicy != ModelCachePolicy.cacheOnly
          ? await _ensureInBackground(executor, requested, onProgress)
          : [
              for (final (source, sourceOptions) in requested)
                await _ensureFile(source, sourceOptions, onProgress),
            ];
      await _checkStillStored(files);
    } catch (error, stackTrace) {
      var settling = false;
      try {
        await _lock.run(() {
          settling = true;
          return _settleFailure(id);
        });
      } on FileSystemException {
        // The reference cannot be put back without the lock, so it stays
        // until a release, and the call reports its own failure.
        if (!settling) {
          _endClaim(id, succeeded: false);
        }
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
    _endClaim(id, succeeded: true);
    return ModelStoreEntry(
      id: id,
      model: files.first,
      projector: files.length > 1 ? files[1] : null,
      references: await _readReferences(id),
    );
  }

  /// A release during the call keeps the reference for it, but may have
  /// deleted a file the call had already downloaded.
  Future<void> _checkStillStored(List<ModelCacheEntry> files) async {
    for (final file in files) {
      if (!await File(file.filePath).exists()) {
        throw LlamaStateException(
          'The model was released while ensure was still running.',
        );
      }
    }
  }

  Future<ModelCacheEntry> _ensureFile(
    ModelSource source,
    ModelLoadOptions options,
    ModelDownloadProgressCallback? onProgress,
  ) {
    return _withCachedFileVerification(source, options, (verified) {
      return _withFileLock(
        source,
        options,
        () async => _files.ensureModelWithCacheVerification(
          source,
          await _effectiveOptions(source, options, verified),
          verified,
          onProgress: onProgress,
        ),
        beforeFileLock: options.cachePolicy == ModelCachePolicy.cacheOnly
            ? () async {
                if (await FileSystemEntity.type(
                      _cachedFile(source).path,
                      followLinks: false,
                    ) !=
                    FileSystemEntityType.file) {
                  throw LlamaStateException('No cached model is available.');
                }
              }
            : null,
      );
    });
  }

  Future<T> _withCachedFileVerification<T>(
    ModelSource source,
    ModelLoadOptions options,
    Future<T> Function(VerifiedCachedFile?) attempt,
  ) => withCachedFileVerification(
    attempt,
    takeSnapshot: (file) => _files.snapshotCachedFile(file, options),
    cancelToken: options.cancelToken,
    changedMessage:
        'The cached file "${source.fileName}" changed repeatedly during verification. '
        'Try again once other operations finish.',
  );

  File _cachedFile(ModelSource source) => File(
    p.join(
      _files.defaultCacheDirectory,
      source.cacheDirectoryName,
      source.fileName,
    ),
  );

  /// Core can delete cached bytes on a checksum failure. Other ensures of this
  /// file must wait from the reference check through the core call.
  Future<T> _withFileLock<T>(
    ModelSource source,
    ModelLoadOptions options,
    Future<T> Function() action, {
    Future<void> Function()? beforeFileLock,
  }) {
    final lock = StoreLock(
      p.join(_fileLocksDirectory, '${source.cacheKey}.lock'),
    );
    return lock.run(
      action,
      // A blocking per-file wait can make fcntl report a deadlock when a
      // different call in this process also holds the reference lock.
      nonBlocking: true,
      checkCancelled: options.cancelToken == null
          ? null
          : () => _throwIfCancelled(options),
      beforeFileLock: beforeFileLock,
    );
  }

  /// [options], pinned to the shared file's digest when another app
  /// references the file.
  Future<ModelLoadOptions> _effectiveOptions(
    ModelSource source,
    ModelLoadOptions options,
    VerifiedCachedFile? verified,
  ) async {
    final shared = await _lock.run(
      () async => (await _readEntries()).any(
        (entry) =>
            entry.protectsUnknownFiles ||
            ((entry.cacheKeys?.contains(source.cacheKey) ?? false) &&
                entry.references.any((reference) => reference.appId != appId)),
      ),
    );
    return shared
        ? _sharedFileOptions(source, _cachedFile(source), options, verified)
        : options;
  }

  /// The store's usable copy of [source], or null.
  Future<ModelCacheEntry?> _probe(
    ModelSource source,
    ModelLoadOptions options,
    VerifiedCachedFile? verified,
  ) async {
    try {
      return await _files.ensureModelWithCacheVerification(
        source,
        _copyOptions(
          options,
          cachePolicy: ModelCachePolicy.cacheOnly,
          sha256: options.sha256,
        ),
        verified,
      );
    } on CachedFileChecksumMismatch {
      rethrow;
    } on LlamaStateException {
      _throwIfCancelled(options);
      return null;
    }
  }

  /// Downloads [files] through [executor]. Every transfer is started before
  /// the first is awaited: Android schedules them only while the app is
  /// visible. No file lock is held while one runs: iOS terminates an app
  /// suspended with one in an App Group container.
  Future<List<ModelCacheEntry>> _ensureInBackground(
    BackgroundTransferExecutor executor,
    List<(ModelSource, ModelLoadOptions)> files,
    ModelDownloadProgressCallback? onProgress,
  ) async {
    final token = files.first.$2.cancelToken;
    final releaseKeys = [
      for (final (source, _) in files) '$_transferOwner\n${source.cacheKey}',
    ];
    final releases = [for (final key in releaseKeys) _releases[key] ?? 0];
    final results = [
      for (final (source, options) in files)
        await _withCachedFileVerification(source, options, (verified) {
          return _withFileLock(source, options, () async {
            final effective = await _effectiveOptions(
              source,
              options,
              verified,
            );
            return options.cachePolicy == ModelCachePolicy.refresh
                ? null
                : _probe(source, effective, verified);
          });
        }),
    ];
    final requests = [
      for (final (index, (source, options)) in files.indexed)
        results[index] == null ? _request(source, options) : null,
    ];
    _throwIfCancelled(files.first.$2);
    final claims = List<TransferClaim?>.filled(files.length, null);
    var failed = true;
    try {
      for (final (index, request) in requests.indexed) {
        if (request != null) {
          claims[index] = await TransferJob.join(
            executor,
            request,
            _transferOwner,
          );
        }
      }
      for (final (index, (source, options)) in files.indexed) {
        for (var attempt = 0; results[index] == null; attempt++) {
          final claim = claims[index]!;
          final status = await claim.wait(token, onProgress);
          results[index] = await _importTransfer(
            claim.job,
            source,
            status,
            options,
          );
          if (results[index] != null) {
            break;
          }
          // The staged file is gone, such as after another store directory
          // imported it: transfer once more, unless this app released it.
          if (attempt > 0) {
            throw LlamaModelException(
              'The staged file of the background download of '
              '"${source.fileName}" disappeared.',
            );
          }
          if ((_releases[releaseKeys[index]] ?? 0) != releases[index]) {
            throw TransferJob.cancelledError(source.fileName);
          }
          claims[index] = null;
          claim.leave();
          claims[index] = await TransferJob.join(
            executor,
            requests[index]!,
            _transferOwner,
          );
        }
      }
      failed = false;
      return results.cast<ModelCacheEntry>();
    } finally {
      // Another file's failure says nothing about a transfer until the
      // executor has answered for it. A cancel during that wait still counts.
      if (failed && !(token?.isCancelled ?? false)) {
        await Future.wait([
          for (final claim in claims.nonNulls) claim.job.answered,
        ]);
      }
      final cancelled = token?.isCancelled ?? false;
      for (final claim in claims.nonNulls) {
        // Unless cancelled, a transfer that ended stays staged and one this
        // call found running stays running, for a retry.
        if (failed &&
            (cancelled || claim.job.isUnfinishedStart) &&
            claim.isLast) {
          await claim.job.abort();
        }
        claim.leave();
      }
    }
  }

  String get _transferOwner => '$directory\n$appId';

  /// Moves a completed transfer into the store, or returns null when its
  /// staged file no longer exists.
  Future<ModelCacheEntry?> _importTransfer(
    TransferJob job,
    ModelSource source,
    BackgroundTransferStatus status,
    ModelLoadOptions options,
  ) => job.serializeImport(
    directory,
    () => _importCompletedTransfer(job, source, status, options),
    cancelToken: options.cancelToken,
  );

  Future<ModelCacheEntry?> _importCompletedTransfer(
    TransferJob job,
    ModelSource source,
    BackgroundTransferStatus status,
    ModelLoadOptions options,
  ) async {
    final staged = status.filePath!;
    var pin = options.sha256;
    PreparedModelImport? prepared;

    Future<bool> stagedMissing() async =>
        await FileSystemEntity.type(staged, followLinks: false) ==
        FileSystemEntityType.notFound;

    void throwKnownRejection(String? digest) {
      if (job.rejected[digest] case final error?) throw error;
    }

    bool preferCached() =>
        options.cachePolicy != ModelCachePolicy.refresh ||
        job.importedInto.contains(directory);

    Future<T> underFileLock<T>(
      Future<T> Function(void Function(), VerifiedCachedFile?) action,
    ) => _withCachedFileVerification(source, options, (verified) async {
      Future<void> Function()? discard;
      try {
        return await _withFileLock(
          source,
          options,
          () => action(() => discard ??= job.deferDiscard(), verified),
        );
      } finally {
        await discard?.call();
      }
    });

    Future<ModelLoadOptions> effectiveOptions(
      void Function() discard,
      VerifiedCachedFile? verified,
    ) async {
      try {
        return await _effectiveOptions(source, options, verified);
      } on LlamaModelException {
        discard();
        rethrow;
      }
    }

    Future<ModelCacheEntry?> probe(
      void Function() discard,
      ModelLoadOptions effective,
      VerifiedCachedFile? verified,
    ) async {
      if (!preferCached()) return null;
      try {
        final cached = await _probe(source, effective, verified);
        if (cached != null) discard();
        return cached;
      } on CachedFileChecksumMismatch {
        discard();
        rethrow;
      }
    }

    Future<ModelCacheEntry?> probePresentFile() async {
      if (!preferCached() ||
          await FileSystemEntity.type(
                _cachedFile(source).path,
                followLinks: false,
              ) !=
              FileSystemEntityType.file) {
        return null;
      }
      return underFileLock(
        (discard, verified) async =>
            probe(discard, await effectiveOptions(discard, verified), verified),
      );
    }

    try {
      final cached = await probePresentFile();
      if (cached != null) return cached;

      for (var round = 0; round < 4; round++) {
        _throwIfCancelled(options);
        throwKnownRejection(pin);
        if (prepared == null || prepared.sha256 != pin) {
          await prepared?.dispose();
          prepared = null;
          final missing = await stagedMissing();
          throwKnownRejection(pin);
          if (missing) return null;
          try {
            prepared = await TransferJob.prepareImport(
              staged,
              () => _files.prepareDownloadedFile(
                source,
                staged,
                options: _withSha256(options, pin),
                expectedBytes: status.totalBytes,
                etag: status.etag,
                lastModified: status.lastModified,
              ),
            );
          } on LlamaModelException catch (error) {
            final winner = await probePresentFile();
            if (winner != null) return winner;
            final missing = await stagedMissing();
            throwKnownRejection(pin);
            if (missing && !_isChecksumMismatch(error)) return null;
            if (error.details == null) {
              job.rejected[pin] = error;
              await job.discard();
            }
            rethrow;
          } on FileSystemException {
            final missing = await stagedMissing();
            throwKnownRejection(pin);
            if (missing) return null;
            rethrow;
          }
        }

        final verified = prepared;
        final result = await underFileLock((discard, cachedVerification) async {
          final effective = await effectiveOptions(discard, cachedVerification);
          final cached = await probe(discard, effective, cachedVerification);
          if (cached != null) return (entry: cached, missing: false, pin: pin);
          final requiredPin = effective.sha256;
          throwKnownRejection(requiredPin);
          if (verified.sha256 != requiredPin) {
            return (entry: null, missing: false, pin: requiredPin);
          }
          try {
            final entry = await _files.commitDownloadedFile(
              verified,
              cancelToken: options.cancelToken,
            );
            if (entry != null) {
              job.importedInto.add(directory);
              discard();
            }
            return (entry: entry, missing: false, pin: pin);
          } on LlamaModelException catch (error) {
            if (error.details == null) {
              final missing = await stagedMissing();
              throwKnownRejection(requiredPin);
              if (missing) {
                return (entry: null, missing: true, pin: pin);
              }
              job.rejected[requiredPin] = error;
              discard();
            }
            rethrow;
          }
        });
        if (result.entry != null || result.missing) return result.entry;
        if (result.pin != pin) {
          pin = result.pin;
          continue;
        }

        try {
          await TransferJob.stageImport(
            () => verified.stageCopy(cancelToken: options.cancelToken),
          );
        } on LlamaModelException catch (error) {
          final winner = await probePresentFile();
          if (winner != null) return winner;
          final missing = await stagedMissing();
          throwKnownRejection(pin);
          final checksumMismatch = _isChecksumMismatch(error);
          if (missing && !checksumMismatch) return null;
          if (checksumMismatch) {
            // The rejected copy is disposed below. A staging failure does
            // not establish that the original transfer is bad.
            job.rejected[pin] = error;
          }
          rethrow;
        }
      }
      throw LlamaModelException(
        'The shared model changed repeatedly while importing "${source.fileName}". '
        'Try again once other imports finish.',
      );
    } finally {
      await prepared?.dispose();
    }
  }

  static bool _isChecksumMismatch(LlamaModelException error) =>
      error.details == null && error.message.startsWith('Checksum mismatch ');

  BackgroundTransferRequest _request(
    ModelSource source,
    ModelLoadOptions options,
  ) {
    final url = source.resolvedUri!;
    if (!_allowCredentials &&
        (options.bearerToken != null ||
            options.headers.isNotEmpty ||
            url.userInfo.isNotEmpty ||
            url.hasFragment ||
            (url.hasQuery && url.query != 'download=true'))) {
      throw LlamaUnsupportedException(
        'ModelStore does not hand credentials to a background transfer by '
        'default: "${source.fileName}" has a bearer token, headers or a URL '
        'with a query, userinfo or fragment. Open the store with '
        'allowCredentials: true, or without backgroundDownloads.',
      );
    }
    return BackgroundTransferRequest(
      id: source.cacheKey,
      url: url,
      fileName: source.fileName,
      bearerToken: options.bearerToken,
      headers: options.headers,
    );
  }

  /// The background transfers of the executor passed to [open], including ones
  /// from earlier runs that no [ensure] has imported yet. Empty without a
  /// supported executor.
  Future<List<BackgroundTransferStatus>> backgroundTransfers() async {
    final executor = _executor;
    if (executor == null || !executor.isSupported) {
      return const <BackgroundTransferStatus>[];
    }
    return TransferJob.guard(executor.statuses);
  }

  /// Reads only this app's references, so that another app's unreadable one
  /// does not fail a release. Call it under the store lock.
  Future<bool> _appReferences(String cacheKey) async {
    await for (final entity in Directory(_entriesDirectory).list()) {
      final id = p.basename(entity.path);
      if ((await _entryCacheKeys(id)).contains(cacheKey) &&
          await _referenceFile(id).exists()) {
        return true;
      }
    }
    return false;
  }

  Future<List<String>> _entryCacheKeys(String id) async {
    final file = File(p.join(_entriesDirectory, id, _entryFileName));
    return _cacheKeysOf(await _readJson(file), id) ?? const <String>[];
  }

  /// Cancels the transfers of [cacheKeys] that no other store waits for,
  /// returning the first error the executor threw.
  Future<LlamaException?> _cancelTransfers(Set<String> cacheKeys) async {
    LlamaException? failure;
    for (final cacheKey in cacheKeys) {
      if (TransferJob.isAwaitedElsewhere(cacheKey, _transferOwner)) {
        continue;
      }
      // Tells this app's calls not to start the transfer again.
      final releaseKey = '$_transferOwner\n$cacheKey';
      _releases[releaseKey] = (_releases[releaseKey] ?? 0) + 1;
      final error = await TransferJob.cancel(_executor!, cacheKey);
      failure ??= error;
    }
    return failure;
  }

  /// Runs [action], which drops references, under the store lock, even when it
  /// fails then: keeps the reference of every entry an `ensure` of this app is
  /// still running for, and cancels the transfers of the cache keys it added
  /// that no entry of this app still needs.
  Future<void> _releasing(
    Future<void> Function(Set<String> entryIds, Set<String> cacheKeys) action,
  ) async {
    final entryIds = <String>{};
    final cacheKeys = <String>{};
    final unneeded = <String>{};
    LlamaException? failure;
    try {
      await _lock.run(() async {
        try {
          await action(entryIds, cacheKeys);
        } finally {
          final executor = _executor;
          if (executor != null && executor.isSupported) {
            for (final cacheKey in cacheKeys) {
              if (!await _appReferences(cacheKey)) {
                unneeded.add(cacheKey);
              }
            }
          }
          for (final id in entryIds) {
            await _keepForPending(id);
          }
        }
      });
    } finally {
      failure = await _cancelTransfers(unneeded);
    }
    if (failure != null) {
      throw failure;
    }
  }

  /// Writes the reference to [id] again while an `ensure` of it runs, for that
  /// call to keep when it succeeds and to drop when it fails.
  Future<void> _keepForPending(String id) async {
    final claims = _claims[_referenceFile(id).path];
    if (claims == null) {
      return;
    }
    final (_, token) = await _writeReference(id, claims.cacheKeys);
    claims
      ..baseline = null
      ..succeeded = false
      ..tokens.add(token);
  }

  Future<ModelLoadOptions> _sharedFileOptions(
    ModelSource source,
    File file,
    ModelLoadOptions options,
    VerifiedCachedFile? verified,
  ) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return options;
    }
    final name = p.basename(file.path);
    final metadata = File(p.join(file.parent.path, 'metadata.json'));
    final metadataType = await FileSystemEntity.type(
      metadata.path,
      followLinks: false,
    );
    if (type != FileSystemEntityType.file ||
        await FileSystemEntity.type(file.parent.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw _unreadableSharedFile(name);
    }
    if (metadataType == FileSystemEntityType.link) {
      throw LlamaModelException(
        'The cache metadata for the shared file "$name" is a symbolic link. '
        'Restore the metadata file, then try again.',
      );
    }
    final metadataJson = await _readJson(metadata);
    final json = metadataJson?['schema_version'] == 1 ? metadataJson : null;
    final rawDigest = json?['sha256'];
    final normalizedDigest =
        rawDigest is String && _sha256Pattern.hasMatch(rawDigest)
        ? rawDigest.toLowerCase()
        : null;
    final repairDigest = rawDigest != normalizedDigest;
    if (repairDigest) {
      json!['sha256'] = normalizedDigest;
    }
    final cached = _decodeCacheMetadata(json);
    if (cached != null &&
        (cached.cacheKey != source.cacheKey ||
            cached.fileName != source.fileName)) {
      throw LlamaModelException(
        'The cache metadata for the shared file "$name" identifies a '
        'different file. Restore the metadata file, then try again.',
      );
    }
    final stored = cached?.sha256;
    final requested = options.sha256;
    final pin = stored ?? requested;
    final bytes = cached?.bytes;
    try {
      if ((pin == null || verified == null) &&
          bytes != null &&
          await file.length() != bytes) {
        throw _corruptSharedFile(name, 'byte length');
      }
      if (pin != null) {
        final current = verified != null && verified.hasOutcome
            ? await verified.snapshot.unchangedStat(file)
            : null;
        if (current == null) {
          throw CachedFileNeedsLockFreeVerification(file);
        }
        if (bytes != null && current.size != bytes) {
          throw _corruptSharedFile(name, 'byte length');
        }
        if (verified!.sha256 != pin) {
          throw stored == null
              ? _unverifiedSharedPinConflict(name)
              : _corruptSharedFile(name, 'SHA-256');
        }
      }
      if (requested != null && requested != pin) {
        throw _sharedPinConflict(name);
      }
      if (repairDigest &&
          json!['cache_key'] == source.cacheKey &&
          json['file_name'] == source.fileName) {
        // Core compares the stored string literally, even when it is invalid.
        await _writeAtomically(metadata, jsonEncode(json));
      }
    } on FileSystemException {
      throw _unreadableSharedFile(name);
    }
    return _withSha256(options, pin);
  }

  static LlamaModelException _unreadableSharedFile(String name) =>
      LlamaModelException(
        'Cannot verify the shared file "$name". Check the file and its '
        'cache metadata, then try again.',
      );

  static LlamaModelException _corruptSharedFile(String name, String check) =>
      LlamaModelException(
        'The shared file "$name" fails its recorded $check check. Release '
        'the model in the other apps that use it, then load it again.',
      );

  static LlamaModelException _sharedPinConflict(
    String name,
  ) => LlamaModelException(
    'The requested SHA-256 differs from the shared file "$name". Use a digest '
    'that matches this file or choose a different model source.',
  );

  /// Without a recorded digest, a wrong pin and a corrupt file look the same.
  static LlamaModelException _unverifiedSharedPinConflict(
    String name,
  ) => LlamaModelException(
    'The requested SHA-256 differs from the shared file "$name", which has no '
    'recorded digest. Check the requested digest. If it is correct, the file '
    'is corrupt or outdated: release the model in the other apps that use it, '
    'then load it again.',
  );

  static ModelCacheEntry? _decodeCacheMetadata(Map<String, Object?>? json) {
    if (json == null) {
      return null;
    }
    try {
      return ModelCacheEntry.fromJson(json);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    } on TypeError {
      return null;
    }
  }

  static void _throwIfCancelled(ModelLoadOptions options) {
    if (options.cancelToken?.isCancelled ?? false) {
      throw LlamaStateException('Model download was cancelled.');
    }
  }

  static ModelLoadOptions _withSha256(ModelLoadOptions options, String? pin) {
    if (pin == options.sha256) {
      return options;
    }
    return _copyOptions(options, cachePolicy: options.cachePolicy, sha256: pin);
  }

  static ModelLoadOptions _copyOptions(
    ModelLoadOptions options, {
    required ModelCachePolicy cachePolicy,
    required String? sha256,
  }) {
    return ModelLoadOptions(
      cachePolicy: cachePolicy,
      sha256: sha256,
      bearerToken: options.bearerToken,
      headers: options.headers,
      cancelToken: options.cancelToken,
      resume: options.resume,
      maxRetries: options.maxRetries,
    );
  }

  /// The entries whose files are all in the store, most recently used first.
  Future<List<ModelStoreEntry>> entries() async {
    final result = <ModelStoreEntry>[];
    for (final record in await _readEntries()) {
      final cacheKeys = record.cacheKeys;
      if (cacheKeys == null) {
        continue;
      }
      final files = <ModelCacheEntry>[];
      for (final cacheKey in cacheKeys) {
        final file = await _files.get(cacheKey);
        if (file == null) {
          break;
        }
        files.add(file);
      }
      if (files.length != cacheKeys.length) {
        continue;
      }
      result.add(
        ModelStoreEntry(
          id: record.id,
          model: files.first,
          projector: files.length > 1 ? files[1] : null,
          references: record.references,
        ),
      );
    }
    result.sort((a, b) => _lastUsed(b).compareTo(_lastUsed(a)));
    return result;
  }

  /// Drops this app's reference to the entry [entryId] and, when no app
  /// references it any more, deletes the entry and every file of it that no
  /// other referenced entry holds.
  ///
  /// While an [ensure] of this app is still running for the entry, the
  /// reference stays for that call: it keeps it when it succeeds and drops it
  /// when it fails. It fails when a file it needs was already deleted.
  ///
  /// Throws [LlamaArgumentException] when [entryId] is not an id from
  /// [entryIdFor] or [ModelStoreEntry.id]. When a file could not be deleted,
  /// the reference and the entry are gone anyway and the file stays, intact
  /// and reusable by a later [ensure], for a later [prune]: the call throws
  /// the [FileSystemException] of a file the OS refuses to delete, after
  /// deleting the others, else [ModelCacheEntryInUseException] for a file
  /// downloading elsewhere.
  ///
  /// Also cancels the background transfers of the entry's files that no other
  /// entry of this app needs, as [remove] and [clear] do for theirs, and throws
  /// a [LlamaException] when the executor cannot.
  Future<void> release(String entryId) async {
    if (!_entryIdPattern.hasMatch(entryId)) {
      throw LlamaArgumentException(
        'ModelStore entry ids are 64 lowercase hex characters.',
        name: 'entryId',
        invalidValue: entryId,
      );
    }
    return _releasing((entryIds, cacheKeys) async {
      entryIds.add(entryId);
      cacheKeys.addAll(await _entryCacheKeys(entryId));
      await _dropReference(entryId);
      await _collect(<String>{entryId});
    });
  }

  /// Ensures [source] is in the store, recording this app's reference to it
  /// as an entry of its own, so the store works as an engine's download
  /// manager through `ModelFileStore(downloadManager: store)`.
  ///
  /// A local [ModelSource.path] file and a [ModelCachePolicy.noCache]
  /// download are passed to the store's file manager without a reference.
  /// Throws [LlamaUnsupportedException] for a
  /// [ModelLoadOptions.cacheDirectory].
  @override
  Future<ModelCacheEntry> ensureModel(
    ModelSource source, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    _rejectCacheDirectory(options.cacheDirectory);
    if (source.isLocal || options.cachePolicy == ModelCachePolicy.noCache) {
      return _files.ensureModel(
        source,
        options: options,
        onProgress: onProgress,
      );
    }
    final entry = await ensure(
      LlamaModel(source),
      options: options,
      onProgress: onProgress,
    );
    return entry.model;
  }

  /// Lists the store's files. Throws [LlamaUnsupportedException] for a
  /// [cacheDirectory].
  @override
  Future<List<ModelCacheEntry>> list({String? cacheDirectory}) async {
    _rejectCacheDirectory(cacheDirectory);
    return _files.list();
  }

  /// Gets the store's file for [cacheKey]. Throws
  /// [LlamaUnsupportedException] for a [cacheDirectory].
  @override
  Future<ModelCacheEntry?> get(
    String cacheKey, {
    String? cacheDirectory,
  }) async {
    _rejectCacheDirectory(cacheDirectory);
    return _files.get(cacheKey);
  }

  /// Drops this app's references to every entry holding the file for
  /// [cacheKey], then deletes the file unless another app still references
  /// it.
  ///
  /// Throws the [FileSystemException] of a file the OS refuses to delete, as
  /// [release] does, else [ModelCacheEntryInUseException] naming the file's
  /// directory when it is kept because another app references it or because
  /// it is downloading elsewhere. Throws [LlamaUnsupportedException] for a
  /// [cacheDirectory].
  @override
  Future<void> remove(String cacheKey, {String? cacheDirectory}) async {
    _rejectCacheDirectory(cacheDirectory);
    return _releasing((entryIds, cacheKeys) async {
      cacheKeys.add(cacheKey);
      final holders = <String>{
        for (final record in await _readEntries())
          if (record.cacheKeys?.contains(cacheKey) ?? false) record.id,
      };
      entryIds.addAll(holders);
      for (final id in holders) {
        await _dropReference(id);
      }
      await _collect(holders, orphans: <String>{cacheKey});
    });
  }

  /// Drops every reference this app holds, then deletes every file no app
  /// references.
  ///
  /// Throws the first [FileSystemException] of a file the OS refuses to
  /// delete, after deleting the others, else
  /// [ModelCacheEntryInUseException] naming the directories of the files kept
  /// because other apps reference them or because they are downloading
  /// elsewhere. Throws [LlamaUnsupportedException] for a [cacheDirectory].
  @override
  Future<void> clear({String? cacheDirectory}) async {
    _rejectCacheDirectory(cacheDirectory);
    try {
      await _releasing((entryIds, cacheKeys) async {
        final records = await _readEntries();
        for (final record in records) {
          entryIds.add(record.id);
          cacheKeys.addAll(record.cacheKeys ?? const <String>[]);
          await _dropReference(record.id);
        }
        await _collect(<String>{
          for (final record in records) record.id,
        }, clearOrphans: true);
      });
    } finally {
      await sweepAbandonedModelImports(
        Directory(_files.defaultCacheDirectory),
        bestEffort: true,
      );
    }
  }

  /// Deletes files no app references: those last used more than [maxAge]
  /// ago, then the least recently used until the store holds at most
  /// [maxBytes]. Returns the deleted files.
  ///
  /// Never deletes a file an app references, so the store can stay above
  /// [maxBytes]; [release] references first. Also deletes leftover entries
  /// without references and file metadata whose file is gone. Skips files
  /// downloading elsewhere and files the OS refuses to delete, and leaves
  /// them out of the result, so one such file does not stop the rest.
  /// With [maxAge], also deletes unreferenced partials with proven ownership
  /// whose files are all older than that duration. Those partials do not
  /// appear in the result. Other partials stay. Throws
  /// [LlamaUnsupportedException] for a [cacheDirectory].
  @override
  Future<List<ModelCacheEntry>> prune({
    Duration? maxAge,
    int? maxBytes,
    String? cacheDirectory,
  }) async {
    _rejectCacheDirectory(cacheDirectory);
    return _lock.run(() async {
      final records = await _readEntries();
      if (records.any((record) => record.protectsUnknownFiles)) {
        await sweepAbandonedModelImports(
          Directory(_files.defaultCacheDirectory),
          bestEffort: true,
        );
        return const <ModelCacheEntry>[];
      }
      final referenced = <String>{
        for (final record in records)
          if (record.references.isNotEmpty) ...?record.cacheKeys,
      };
      final files = (await _files.list())
        ..sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
      var total = 0;
      for (final file in files) {
        total += await _fileLength(file);
      }
      final now = DateTime.now().toUtc();
      final removed = <ModelCacheEntry>[];
      for (final file in files) {
        if (referenced.contains(file.cacheKey)) {
          continue;
        }
        final expired =
            maxAge != null && now.difference(file.updatedAt.toUtc()) > maxAge;
        final overBudget = maxBytes != null && total > maxBytes;
        if (!expired && !overBudget) {
          continue;
        }
        final length = await _fileLength(file);
        try {
          await _files.remove(file.cacheKey);
        } on ModelCacheEntryInUseException {
          continue;
        } on FileSystemException {
          // A file the OS refuses to delete stays, as one in use does.
          continue;
        }
        removed.add(file);
        total -= length;
      }
      final unreferenced = records.where((record) => record.references.isEmpty);
      try {
        if (maxAge != null || unreferenced.isNotEmpty) {
          await _prunePartials(unreferenced, referenced, maxAge);
        }
        removed.addAll(await _files.prune());
      } on FileSystemException {
        // Leave files or entries we cannot inspect for a later prune.
      }
      return removed;
    });
  }

  Future<void> _prunePartials(
    Iterable<_EntryRecord> unreferenced,
    Set<String> referenced,
    Duration? maxAge,
  ) async {
    final partials = await _readPartialInventory();
    if (maxAge != null) {
      for (final key in partials.paths.keys) {
        if (referenced.contains(key)) {
          continue;
        }
        try {
          await _files.removePartialDownload(key, maxAge: maxAge);
        } on ModelCacheEntryInUseException {
          // Leave it for a later prune.
        } on FileSystemException {
          // Leave it for a later prune.
        }
      }
    }
    if (!partials.complete) {
      return;
    }
    final remaining = <String>{};
    for (final candidate in partials.paths.entries) {
      for (final path in candidate.value) {
        if (await Directory(path).exists()) {
          remaining.add(candidate.key);
          break;
        }
      }
    }
    for (final record in unreferenced) {
      if (!(record.cacheKeys?.any(remaining.contains) ?? false)) {
        await _deleteEntryDirectory(record.id);
      }
    }
  }

  Future<_PartialInventory> _readPartialInventory({
    bool includeStaleMetadata = false,
  }) async {
    final inventory = _PartialInventory();
    final root = Directory(_files.defaultCacheDirectory);
    await for (final directory in root.list(followLinks: false)) {
      if (directory is! Directory ||
          const {
            '.locks',
            modelImportStagingDirectoryName,
          }.contains(p.basename(directory.path)) ||
          _transientDirectory.hasMatch(p.basename(directory.path))) {
        continue;
      }
      try {
        final files = (await directory.list(followLinks: false).toList())
            .whereType<File>();
        final hasPart = files.any((file) => file.path.endsWith('.part'));
        for (final file in files) {
          final sidecar = file.path.endsWith('.part.json');
          if (!sidecar &&
              !((hasPart || includeStaleMetadata) &&
                  p.basename(file.path) == 'metadata.json')) {
            continue;
          }
          if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file) {
            continue;
          }
          final Map<String, Object?>? json;
          try {
            final decoded = jsonDecode(await file.readAsString());
            json = decoded is Map<String, Object?> ? decoded : null;
          } on FormatException {
            continue;
          }
          final key = json?['cache_key'];
          if (key is String && _entryIdPattern.hasMatch(key)) {
            if (sidecar || hasPart) {
              (inventory.paths[key] ??= <String>{}).add(directory.path);
            } else {
              inventory.metadataOnlyKeys.add(key);
            }
          }
        }
      } on FileSystemException {
        inventory.complete = false;
      }
    }
    return inventory;
  }

  void _checkEnsureArguments(
    List<ModelSource> sources,
    ModelLoadOptions options,
  ) {
    _rejectCacheDirectory(options.cacheDirectory);
    if (options.cachePolicy == ModelCachePolicy.noCache) {
      throw LlamaUnsupportedException(
        'ModelStore keeps every file it downloads, so it does not support '
        'ModelCachePolicy.noCache. Use DefaultModelDownloadManager for '
        'transient downloads.',
      );
    }
    if (sources.any((source) => source.isLocal)) {
      throw LlamaUnsupportedException(
        'ModelStore holds downloaded files only; load a local ModelSource.path '
        'file directly.',
      );
    }
    if (options.bearerToken != null || options.headers.isNotEmpty) {
      final origins = <String>{
        for (final source in sources)
          if (source.resolvedUri case final url?)
            '${url.scheme}://${url.host}:${url.port}',
      };
      if (origins.length > 1) {
        throw LlamaArgumentException(
          'ModelStore entry would send ModelLoadOptions.bearerToken or headers '
          'to more than one host (${origins.join(', ')}). Credentials are '
          'never forwarded across hosts: load these files from one host, or '
          'leave bearerToken and headers unset.',
          name: 'options',
        );
      }
    }
  }

  void _rejectCacheDirectory(String? cacheDirectory) {
    if (cacheDirectory != null) {
      throw LlamaUnsupportedException(
        'ModelStore keeps its files in its own directory, so it does not take '
        'a cacheDirectory.',
      );
    }
  }

  /// Records this app's reference to [id], rewriting an entry file this
  /// version cannot read, and returns the token it wrote.
  Future<String> _addReference(String id, List<String> cacheKeys) async {
    final file = _referenceFile(id);
    final (current, token) = await _writeReference(id, cacheKeys);
    // Looked up only now: a call that succeeded meanwhile may have ended
    // the record.
    final claims = _claims[file.path] ??= _ReferenceClaims(cacheKeys);
    if (!claims.wrote(current)) {
      // A release, or another process of this app, changed the reference
      // since these calls wrote it: failing calls go back to that state.
      claims
        ..baseline = current
        ..succeeded = false;
    }
    claims
      ..inFlight += 1
      ..tokens.add(token);
    return token;
  }

  /// Writes this app's reference to [id], returning the contents it replaced
  /// and the token it wrote.
  Future<(String?, String)> _writeReference(
    String id,
    List<String> cacheKeys,
  ) async {
    final entryDirectory = p.join(_entriesDirectory, id);
    final entryFile = File(p.join(entryDirectory, _entryFileName));
    if (_cacheKeysOf(await _readJson(entryFile), id) == null) {
      await Directory(entryDirectory).create(recursive: true);
      await _writeAtomically(
        entryFile,
        jsonEncode(<String, Object?>{
          'schema_version': _schemaVersion,
          'id': id,
          'cache_keys': cacheKeys,
        }),
      );
    }
    final file = _referenceFile(id);
    final current = await _readText(file);
    final token = _randomToken();
    await Directory(p.dirname(file.path)).create(recursive: true);
    await _writeAtomically(
      file,
      jsonEncode(<String, Object?>{
        'schema_version': _schemaVersion,
        'app_id': appId,
        'last_used_at': DateTime.now().toUtc().toIso8601String(),
        'token': token,
      }),
    );
    return (current, token);
  }

  /// Ends one `ensure` of [id] in this isolate's record, returning the record
  /// when it was the last of overlapping calls that all failed.
  _ReferenceClaims? _endClaim(String id, {required bool succeeded}) {
    final path = _referenceFile(id).path;
    final claims = _claims[path]!;
    claims.inFlight -= 1;
    claims.succeeded = claims.succeeded || succeeded;
    if (claims.inFlight > 0) {
      return null;
    }
    _claims.remove(path);
    return claims.succeeded ? null : claims;
  }

  /// Ends one failed `ensure` of [id], and when it is the last of this
  /// isolate's overlapping calls, they all failed and the reference is still
  /// one they wrote, puts back the reference from before them.
  Future<void> _settleFailure(String id) async {
    final claims = _endClaim(id, succeeded: false);
    if (claims == null) {
      return;
    }
    final file = _referenceFile(id);
    // Not rewritten since by this app in another process, or released.
    if (!claims.wrote(await _readText(file))) {
      return;
    }
    final baseline = claims.baseline;
    if (baseline == null) {
      await _dropReference(id);
    } else {
      await _writeAtomically(file, baseline);
    }
  }

  /// Drops this app's reference to [id]. An overlapping `ensure` that writes
  /// the reference again after this takes the drop as its baseline.
  Future<void> _dropReference(String id) async {
    try {
      await _referenceFile(id).delete();
    } on PathNotFoundException {
      // Already released.
    }
  }

  /// Deletes the entries among [candidates] that no app references, then the
  /// files of those entries, and the [orphans], that no remaining referenced
  /// entry holds. Throws the first [FileSystemException] of a file the OS
  /// refused to delete, after trying the others, else
  /// [ModelCacheEntryInUseException] for the [orphans] kept because an entry
  /// references them and for files downloading elsewhere.
  Future<void> _collect(
    Set<String> candidates, {
    Set<String> orphans = const <String>{},
    bool clearOrphans = false,
  }) async {
    final records = await _readEntries();
    final unreferenced = <String>{...orphans};
    final referenced = <String>{};
    for (final record in records) {
      if (record.references.isNotEmpty) {
        referenced.addAll(record.cacheKeys ?? const <String>[]);
      } else if (candidates.contains(record.id)) {
        unreferenced.addAll(record.cacheKeys ?? const <String>[]);
        await _deleteEntryDirectory(record.id);
      }
    }
    (FileSystemException, StackTrace)? denied;
    final requested = <String>{...orphans};
    final protectsUnknownFiles = records.any(
      (record) => record.protectsUnknownFiles,
    );
    if (clearOrphans) {
      try {
        requested.addAll((await _files.list()).map((entry) => entry.cacheKey));
      } on FileSystemException catch (error, stackTrace) {
        denied = (error, stackTrace);
      }
    }
    _PartialInventory? partials;
    if (clearOrphans ||
        requested.any(referenced.contains) ||
        (requested.isNotEmpty && protectsUnknownFiles)) {
      try {
        partials = await _readPartialInventory(
          includeStaleMetadata: clearOrphans,
        );
        if (clearOrphans) {
          requested.addAll(partials.paths.keys);
          unreferenced.addAll(partials.metadataOnlyKeys);
        }
      } on FileSystemException catch (error, stackTrace) {
        denied ??= (error, stackTrace);
      }
    }
    unreferenced.addAll(requested);
    if (protectsUnknownFiles) {
      referenced.addAll(unreferenced);
    }
    final kept = <String>{};
    for (final cacheKey in requested.intersection(referenced)) {
      kept.addAll(partials?.paths[cacheKey] ?? const <String>{});
      try {
        final file = await _files.get(cacheKey);
        if (file != null) {
          kept.add(p.dirname(file.filePath));
        }
      } on FileSystemException catch (error, stackTrace) {
        denied ??= (error, stackTrace);
      }
    }
    final removals = <Future<void> Function(String)>[
      _files.removePartialDownload,
      _files.remove,
    ];
    for (final cacheKey in unreferenced.difference(referenced)) {
      for (final remove in removals) {
        try {
          await remove(cacheKey);
        } on ModelCacheEntryInUseException catch (error) {
          kept.addAll(error.entryDirectories);
        } on FileSystemException catch (error, stackTrace) {
          denied ??= (error, stackTrace);
        }
      }
    }
    if (denied != null) {
      Error.throwWithStackTrace(denied.$1, denied.$2);
    }
    if (kept.isNotEmpty) {
      throw ModelCacheEntryInUseException(
        '${kept.length} model store '
        '${kept.length == 1 ? 'file was' : 'files were'} not removed because '
        'of an app reference, active use, or an unavailable cache lock.',
        entryDirectories: kept.toList(),
      );
    }
  }

  Future<void> _deleteEntryDirectory(String id) async {
    try {
      await Directory(p.join(_entriesDirectory, id)).delete(recursive: true);
    } on PathNotFoundException {
      // Already deleted.
    }
  }

  Future<List<_EntryRecord>> _readEntries() async {
    final root = Directory(_entriesDirectory);
    if (!await root.exists()) {
      return const <_EntryRecord>[];
    }
    final records = <_EntryRecord>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) {
        continue;
      }
      final id = p.basename(entity.path);
      final json = await _readJson(File(p.join(entity.path, _entryFileName)));
      records.add(
        _EntryRecord(
          id: id,
          cacheKeys: _cacheKeysOf(json, id),
          references: await _readReferences(id),
        ),
      );
    }
    return records;
  }

  Future<List<ModelStoreReference>> _readReferences(String id) async {
    final directory = Directory(
      p.join(_entriesDirectory, id, _referencesDirectoryName),
    );
    final references = <ModelStoreReference>[];
    try {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File || p.extension(entity.path) != '.json') {
          continue;
        }
        final json = await _readJson(entity);
        final referenceAppId = json?['app_id'];
        final lastUsedAt = DateTime.tryParse('${json?['last_used_at']}');
        if (referenceAppId is String && lastUsedAt != null) {
          references.add(
            ModelStoreReference(appId: referenceAppId, lastUsedAt: lastUsedAt),
          );
        } else {
          // A reference that cannot be read still keeps the files.
          references.add(
            ModelStoreReference(
              appId: p.basenameWithoutExtension(entity.path),
              lastUsedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
            ),
          );
        }
      }
    } on PathNotFoundException {
      return references;
    }
    references.sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
    return references;
  }

  File _referenceFile(String id) {
    final appKey = sha256.convert(utf8.encode(appId)).toString();
    return File(
      p.join(_entriesDirectory, id, _referencesDirectoryName, '$appKey.json'),
    );
  }

  static DateTime _lastUsed(ModelStoreEntry entry) {
    return entry.references.isEmpty
        ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)
        : entry.references.first.lastUsedAt;
  }

  static Future<int> _fileLength(ModelCacheEntry file) async {
    try {
      return await File(file.filePath).length();
    } on FileSystemException {
      return 0;
    }
  }

  /// The file cache keys an entry file names, or null when it cannot be read.
  ///
  /// Later schema versions keep `cache_keys`, so an older store version still
  /// sees which files a newer app's entry protects.
  static List<String>? _cacheKeysOf(Map<String, Object?>? json, String id) {
    final cacheKeys = json?['cache_keys'];
    if (json?['id'] != id ||
        cacheKeys is! List ||
        cacheKeys.isEmpty ||
        cacheKeys.any((key) => key is! String)) {
      return null;
    }
    return cacheKeys.cast<String>();
  }

  static Future<String?> _readText(File file) async {
    try {
      return await file.readAsString();
    } on FileSystemException {
      return null;
    }
  }

  static Future<Map<String, Object?>?> _readJson(File file) async {
    try {
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map<String, Object?> ? decoded : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<void> _writeAtomically(File file, String contents) async {
    final temporary = File('${file.path}.${_randomToken()}.tmp');
    await temporary.writeAsString(contents, flush: true);
    await temporary.rename(file.path);
  }

  static final Random _random = Random.secure();

  /// How often each app released a file whose transfer it then cancelled.
  static final Map<String, int> _releases = <String, int>{};

  static final Map<String, _ReferenceClaims> _claims =
      <String, _ReferenceClaims>{};

  static String _randomToken() {
    return List<String>.generate(
      16,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }
}

final class _PartialInventory {
  final paths = <String, Set<String>>{};
  final metadataOnlyKeys = <String>{};
  bool complete = true;
}

/// This isolate's `ensure` calls in flight for one reference file.
final class _ReferenceClaims {
  _ReferenceClaims(this.cacheKeys);

  final List<String> cacheKeys;

  /// The reference file before the first of these calls or, when it changed
  /// since their last write, before the next one; null when there was none.
  String? baseline;

  /// The calls still running.
  int inFlight = 0;

  /// Whether one of the calls succeeded since the last release.
  bool succeeded = false;

  /// The tokens these calls wrote.
  final Set<String> tokens = <String>{};

  /// Whether [reference], the contents of the reference file, is one of
  /// these calls' writes.
  bool wrote(String? reference) {
    if (reference == null) {
      return false;
    }
    try {
      final json = jsonDecode(reference);
      return json is Map && tokens.contains(json['token']);
    } on FormatException {
      return false;
    }
  }
}

final class _EntryRecord {
  const _EntryRecord({
    required this.id,
    required this.cacheKeys,
    required this.references,
  });

  final String id;

  /// The entry's file cache keys, or null when its metadata is unreadable.
  final List<String>? cacheKeys;

  final List<ModelStoreReference> references;

  /// Whether this entry keeps files that cannot be named, so no file may be
  /// deleted.
  bool get protectsUnknownFiles => cacheKeys == null && references.isNotEmpty;
}
