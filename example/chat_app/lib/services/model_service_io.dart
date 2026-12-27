import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';

import '../models/downloadable_model.dart';
import 'model_service_base.dart';

class ModelServiceIO implements ModelService, SharedPinnedModelVerifier {
  static const String _appId = 'com.example.llamadart_chat_example';
  static const int _integrityStampVersion = 1;
  static const int _downloadProvenanceVersion = 2;
  static const List<Duration> _defaultRetryDelays = <Duration>[
    Duration(milliseconds: 500),
    Duration(seconds: 1),
    Duration(seconds: 2),
  ];
  static const String _defaultHfToken = String.fromEnvironment('HF_TOKEN');
  static const bool _enableParallelRangeDownloads = bool.fromEnvironment(
    'LLAMADART_CHAT_PARALLEL_DOWNLOAD',
    defaultValue: false,
  );
  static const int _parallelThresholdBytes = 500 * 1024 * 1024;
  static const int _parallelMaxParts = 4;

  final Future<String?> Function()? _sharedDirectory;
  final Future<Directory> Function() _sharedIntegrityDirectory;
  final Future<Directory> Function() _applicationCacheDirectory;
  final List<DownloadableModel> _sharedCatalog;
  final String _hfToken;
  final Lock _sharedOperations = Lock();
  final Map<String, Lock> _sharedVerificationLocks = {};
  late final Future<ModelStore?> _sharedStore = _openSharedStore();
  final Dio _dio;
  final List<Duration> _retryDelays;
  final Future<String> Function(File file, CancelToken? cancelToken)
  _fileSha256;
  final Map<String, _VerifiedRemoteAsset> _verifiedRemoteAssets = {};
  final Set<String> _failedSharedVerification = {};

  ModelServiceIO({
    Future<String> Function(File file, CancelToken? cancelToken)? fileSha256,
    Dio? dio,
    List<Duration>? retryDelays,
    Future<String?> Function()? sharedDirectory,
    Future<Directory> Function()? sharedIntegrityDirectory,
    Future<Directory> Function()? applicationCacheDirectory,
    List<DownloadableModel>? sharedCatalog,
    String hfToken = _defaultHfToken,
  }) : _sharedDirectory = sharedDirectory,
       _sharedIntegrityDirectory =
           sharedIntegrityDirectory ?? getApplicationSupportDirectory,
       _applicationCacheDirectory =
           applicationCacheDirectory ?? getApplicationCacheDirectory,
       _sharedCatalog = sharedCatalog ?? DownloadableModel.defaultModels,
       _hfToken = hfToken,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 30),
               receiveTimeout: const Duration(seconds: 60),
             ),
           ),
       _retryDelays = List<Duration>.unmodifiable(
         retryDelays ?? _defaultRetryDelays,
       ),
       _fileSha256 = fileSha256 ?? _computeFileSha256;

  static Future<String> _computeFileSha256(
    File file,
    CancelToken? cancelToken,
  ) async {
    final digestSink = _DigestSink();
    final inputSink = sha256.startChunkedConversion(digestSink);
    await for (final chunk in file.openRead()) {
      _throwIfCancelled(cancelToken, file.path);
      inputSink.add(chunk);
    }
    _throwIfCancelled(cancelToken, file.path);
    inputSink.close();
    return digestSink.digest.toString();
  }

  Map<String, Object> _requestHeaders({int? rangeStart, String? ifRange}) {
    final headers = <String, Object>{};
    final token = _hfToken.trim();
    if (token.isNotEmpty) {
      headers['authorization'] = 'Bearer $token';
    }
    if (rangeStart != null && rangeStart > 0) {
      headers['range'] = 'bytes=$rangeStart-';
      if (ifRange != null && ifRange.isNotEmpty) {
        headers['if-range'] = ifRange;
      }
    }
    return headers;
  }

  @override
  Future<String> getModelsDirectory() async {
    final modelsDir = Directory(await _defaultModelsDirectory());
    if (!await modelsDir.exists()) {
      await modelsDir.create(recursive: true);
    }
    return modelsDir.path;
  }

  /// Resolves the managed-cache path for one native model asset.
  String resolveManagedAssetPath(String modelsDir, ModelAssetSource source) =>
      _assetPath(modelsDir, source);

  /// Checks one native model asset using the same integrity and partial-file
  /// rules as the main model library.
  Future<bool> isManagedAssetAvailable(
    String modelsDir,
    ModelAssetSource source, {
    required ModelAssetRole role,
  }) => _isAssetAvailable(modelsDir, source, role: role);

  /// Downloads and verifies one native model asset with resumable transfer
  /// provenance.
  Future<void> downloadManagedAsset({
    required String modelsDir,
    required RemoteModelAssetSource source,
    required ModelAssetRole role,
    required CancelToken cancelToken,
    required void Function(int downloadedBytes, int? totalBytes, bool resumed)
    onProgress,
    void Function()? onVerifying,
  }) async {
    if (await _isAssetAvailable(modelsDir, source, role: role)) {
      final size = await File(_assetPath(modelsDir, source)).length();
      onProgress(size, source.sizeBytes ?? size, false);
      return;
    }
    await _downloadFileWithResume(
      source: source,
      savePath: _assetPath(modelsDir, source),
      cancelToken: cancelToken,
      onProgress: onProgress,
    );
    onVerifying?.call();
    await _verifyDownloadedRemoteAsset(modelsDir, source, cancelToken);
  }

  /// Deletes one managed native model asset and its integrity metadata.
  Future<void> deleteManagedAsset(String modelsDir, ModelAssetSource source) =>
      _deleteCachedAsset(modelsDir, source);

  Future<String> _defaultModelsDirectory() async {
    if (Platform.isAndroid || Platform.isIOS) {
      final dir = await _applicationCacheDirectory();
      return p.join(dir.path, 'models');
    }

    try {
      return llama.DefaultModelDownloadManager.auto().defaultCacheDirectory;
    } catch (_) {
      final dir = await _applicationCacheDirectory();
      return p.join(dir.path, 'models');
    }
  }

  Future<ModelStore?> _openSharedStore() async {
    try {
      final directory = await _sharedDirectory?.call();
      if (directory == null) return null;
      return await ModelStore.open(directory: directory, appId: _appId);
    } on llama.LlamaUnsupportedException {
      return null;
    }
  }

  ({DownloadableModel catalog, llama.LlamaModel model})? _sharedProfile(
    DownloadableModel model, {
    bool loading = false,
  }) {
    if (_sharedDirectory == null || (!loading && _hfToken.trim().isNotEmpty)) {
      return null;
    }
    final source = model.modelSource;
    final mmproj = model.multimodalProjectorSource;
    final catalog = _sharedCatalog.where((entry) {
      return _sameRemoteAsset(entry.modelSource, source) &&
          (mmproj == null ||
              _sameRemoteAsset(entry.multimodalProjectorSource, mmproj));
    }).firstOrNull;
    if (catalog == null) return null;
    final catalogProjector = catalog.multimodalProjectorSource;
    final allowLiteRtLm = catalogProjector == null;
    if (_sharedRemote(catalog.modelSource, allowLiteRtLm: allowLiteRtLm) ==
        null) {
      return null;
    }
    final remote = _sharedRemote(source, allowLiteRtLm: allowLiteRtLm);
    if (remote == null || remote.fileName != source.displayName) return null;

    if (catalogProjector != null && _sharedRemote(catalogProjector) == null) {
      return null;
    }
    final projector = mmproj == null ? null : _sharedRemote(mmproj);
    if (mmproj != null && projector == null) return null;
    return (
      catalog: catalog,
      model: llama.LlamaModel(remote, projector: projector),
    );
  }

  bool _sameRemoteAsset(ModelAssetSource? a, ModelAssetSource b) =>
      a is RemoteModelAssetSource &&
      b is RemoteModelAssetSource &&
      a.url == b.url &&
      a.filename == b.filename &&
      _pin(a) == _pin(b);

  static String? _pin(ModelAssetSource? source) =>
      source is RemoteModelAssetSource
      ? source.sha256?.trim().toLowerCase()
      : null;

  llama.ModelSource? _sharedRemote(
    ModelAssetSource source, {
    bool allowLiteRtLm = false,
  }) {
    if (source is! RemoteModelAssetSource ||
        source.headers?.isNotEmpty == true ||
        llama.hasPersistentCacheSensitiveUrlParts(source.url)) {
      return null;
    }
    final format = llama.ModelFormat.fromPath(source.filename);
    if (format != llama.ModelFormat.gguf &&
        !(allowLiteRtLm &&
            format == llama.ModelFormat.liteRtLm &&
            _pin(source)?.isNotEmpty == true)) {
      return null;
    }
    final remote = llama.ModelSource.parse(source.url);
    // Projector filenames in the flat app cache are prefixed to avoid collisions.
    return remote.isRemote &&
            llama.ModelFormat.fromPath(remote.fileName) == format
        ? remote
        : null;
  }

  Future<ModelStoreEntry?> _sharedEntry(
    ModelStore store,
    llama.LlamaModel model,
  ) async {
    final id = ModelStore.entryIdFor(model);
    return (await store.entries())
        .where(
          (entry) =>
              entry.id == id &&
              entry.references.any(
                (reference) => reference.appId == store.appId,
              ),
        )
        .firstOrNull;
  }

  Future<bool> _downloadToSharedStore({
    required DownloadableModel model,
    required String modelsDir,
    required CancelToken cancelToken,
    required _ProgressDispatcher progress,
  }) async {
    final profile = _sharedProfile(model);
    if (profile == null) return false;
    final store = await _sharedStore;
    if (store == null) return false;
    final sharedModel = profile.model;
    return _withSharedFileChanges(store, sharedModel, () async {
      if (await _hasAnyLocalDownload(modelsDir, profile.catalog)) return false;
      _throwIfCancelled(cancelToken, model.filename);
      final storeCancelToken = llama.ModelDownloadCancelToken();
      unawaited(cancelToken.whenCancel.then((_) => storeCancelToken.cancel()));
      final modelPin = _pin(profile.catalog.modelSource);
      final projectorPin = _pin(model.multimodalProjectorSource);
      final options = llama.ModelLoadOptions(
        sha256: modelPin,
        cancelToken: storeCancelToken,
      );
      final projector = sharedModel.projector;
      final cachedProjector = projector == null
          ? null
          : await store.get(projector.cacheKey);
      final tracker = ModelDownloadProgressTracker(
        includeMmproj: projector != null,
        providedTotalBytes: model.sizeBytes > 0 ? model.sizeBytes : null,
      );
      if (cachedProjector?.bytes case final bytes?) {
        tracker.updateMmproj(bytes, bytes);
      }

      var stageCount = 1;
      var transferredModel = false;
      void report(
        ModelDownloadStage stage,
        llama.ModelDownloadProgress update,
      ) {
        final isModel = stage == ModelDownloadStage.model;
        if (isModel) {
          tracker.updateModel(update.receivedBytes, update.totalBytes);
        } else {
          tracker.updateMmproj(update.receivedBytes, update.totalBytes);
        }
        progress.emit(
          tracker.buildProgress(
            stage: stage,
            stageIndex: !isModel && transferredModel ? 2 : 1,
            stageCount: stageCount,
            stageDownloadedBytes: update.receivedBytes,
            stageTotalBytes: update.totalBytes,
            resumed: false,
          ),
        );
      }

      final textOnly = llama.LlamaModel(sharedModel.source);
      final modelPath = _sharedFilePath(store.directory, sharedModel.source);
      final baseBefore = modelPin == null
          ? null
          : await _sharedFileStat(modelPath);
      final base = await _ensureShared(
        store,
        textOnly,
        options: options,
        onProgress: (update) {
          transferredModel = true;
          if (projector != null && cachedProjector == null) stageCount = 2;
          report(ModelDownloadStage.model, update);
        },
      );
      if (base.model.bytes case final bytes?) {
        tracker.updateModel(bytes, bytes);
      }
      await _confirmSharedDownload(
        store,
        base.model,
        profile.catalog.modelSource,
        before: baseBefore,
      );
      if (projector != null) {
        final modelBefore = modelPin == null
            ? null
            : await _sharedFileStat(modelPath);
        final projectorBefore = projectorPin == null
            ? null
            : await _sharedFileStat(
                _sharedFilePath(store.directory, projector),
              );
        final entry = await _ensureShared(
          store,
          sharedModel,
          options: options,
          projectorSha256: projectorPin,
          onProgress: (update) {
            stageCount = transferredModel ? 2 : 1;
            report(ModelDownloadStage.multimodalProjector, update);
          },
        );
        if (entry.projector?.bytes case final bytes?) {
          tracker.updateMmproj(bytes, bytes);
        }
        await _confirmSharedDownload(
          store,
          entry.model,
          profile.catalog.modelSource,
          before: modelBefore,
        );
        await _confirmSharedDownload(
          store,
          entry.projector!,
          profile.catalog.multimodalProjectorSource,
          before: projectorBefore,
        );
        await _releaseSupersededReference(store, base.id);
      }
      progress.emit(tracker.finalProgress(stageCount: stageCount), force: true);
      return true;
    });
  }

  Future<T> _withSharedFileChanges<T>(
    ModelStore store,
    llama.LlamaModel model,
    Future<T> Function() change,
  ) {
    return _sharedOperations.synchronized(() {
      final paths = {
        _sharedFilePath(store.directory, model.source),
        if (model.projector case final projector?)
          _sharedFilePath(store.directory, projector),
      }.toList()..sort();
      Future<T> acquire(int index) {
        if (index == paths.length) return change();
        final lock = _sharedVerificationLocks.putIfAbsent(
          paths[index],
          Lock.new,
        );
        return lock.synchronized(() => acquire(index + 1));
      }

      return acquire(0);
    });
  }

  Future<void> _releaseSupersededReference(ModelStore store, String id) async {
    try {
      await store.release(id);
    } on FileSystemException {
      // A cleanup failure does not invalidate the completed pair.
    } on llama.ModelCacheEntryInUseException {
      // Release has already dropped the obsolete reference.
    }
  }

  Future<ModelStoreEntry> _ensureShared(
    ModelStore store,
    llama.LlamaModel model, {
    required llama.ModelLoadOptions options,
    String? projectorSha256,
    llama.ModelDownloadProgressCallback? onProgress,
  }) async {
    try {
      return await store.ensure(
        model,
        options: options,
        projectorSha256: projectorSha256,
        onProgress: onProgress,
      );
    } on llama.LlamaModelException catch (error) {
      // Store integrity messages name catalog files. Other failures may carry
      // local paths or transport details and use the screen's generic copy.
      final message = error.message;
      if (message.startsWith('The shared file "') ||
          message.startsWith(
            'The requested SHA-256 differs from the shared file "',
          ) ||
          message.startsWith('The cache metadata for the shared file "') ||
          message.startsWith('Cannot verify the shared file "') ||
          message.startsWith('Checksum mismatch for ')) {
        throw SharedModelIntegrityException(message);
      }
      rethrow;
    }
  }

  Future<void> _confirmSharedDownload(
    ModelStore store,
    llama.ModelCacheEntry entry,
    ModelAssetSource? source, {
    FileStat? before,
  }) async {
    final pin = _pin(source);
    if (source is! RemoteModelAssetSource || pin == null) return;
    final recorded = await store.get(entry.cacheKey);
    if (!_matchesRecordedPin(recorded, pin)) {
      throw SharedModelIntegrityException(
        'The shared file "${entry.fileName}" could not record its expected SHA-256. Check the cache permissions and retry.',
      );
    }
    if (source.sizeBytes != null && recorded!.bytes != source.sizeBytes) {
      throw SharedModelIntegrityException(
        'The shared file "${entry.fileName}" has an unexpected size. Check the catalog and try again.',
      );
    }
    if (before != null) {
      final stamp = await _privateSharedStamp(entry.filePath);
      final after = await _sharedFileStat(entry.filePath);
      if (after != null && _sameFileState(before, after)) {
        await _rememberVerifiedAsset(entry.filePath, stamp, source, after, pin);
      }
    }
    _failedSharedVerification.remove(entry.filePath);
  }

  static bool _matchesRecordedPin(llama.ModelCacheEntry? entry, String? pin) =>
      entry != null && (pin == null || entry.sha256 == pin);

  bool _sharedAssetAvailable(
    llama.ModelCacheEntry? entry,
    ModelAssetSource? source,
  ) {
    if (entry == null || !_matchesRecordedPin(entry, _pin(source))) {
      return false;
    }
    if (source is RemoteModelAssetSource &&
        _pin(source) != null &&
        source.sizeBytes != null &&
        entry.bytes != source.sizeBytes) {
      return false;
    }
    return !_failedSharedVerification.contains(entry.filePath);
  }

  @override
  Future<String?> verifySharedPinnedAssets({
    String? modelPath,
    String? projectorPath,
    CancelToken? cancelToken,
  }) async {
    final configuredPaths = [
      for (final path in [?modelPath, ?projectorPath])
        if (p.isAbsolute(path)) path,
    ];
    if (configuredPaths.isEmpty) return null;
    final configured = await _sharedDirectory?.call();
    if (configured == null) return null;
    final configuredRoot = p.normalize(p.absolute(configured));
    final root = await _resolvePath(Directory(configuredRoot));
    final filesRoot = p.join(root, 'files');
    final paths = <String>[];
    final redirected = <String>[];
    for (final path in configuredPaths) {
      final normalized = p.normalize(path);
      final resolved = await _resolvePath(File(path));
      final directory = p.dirname(p.dirname(normalized));
      if (p.equals(directory, filesRoot) ||
          p.equals(directory, p.join(configuredRoot, 'files'))) {
        final expected = p.join(
          filesRoot,
          p.relative(normalized, from: directory),
        );
        paths.add(expected);
        if (!p.equals(expected, resolved)) redirected.add(expected);
      } else if (p.equals(p.dirname(p.dirname(resolved)), filesRoot)) {
        paths.add(resolved);
      }
    }
    if (paths.isEmpty) return null;

    final unrecognized = [...paths];
    final pinnedFilenames = <String>[];
    final assets =
        <
          ({
            llama.LlamaModel owner,
            llama.ModelSource remote,
            RemoteModelAssetSource source,
            bool isProjector,
          })
        >[];
    for (final catalog in _sharedCatalog) {
      final model = _sharedProfile(catalog, loading: true)?.model;
      if (model == null) continue;
      final projector = model.projector;
      for (final file in [
        (remote: model.source, asset: catalog.modelSource, isProjector: false),
        if (projector != null)
          (
            remote: projector,
            asset: catalog.multimodalProjectorSource!,
            isProjector: true,
          ),
      ]) {
        final path = _sharedFilePath(root, file.remote);
        unrecognized.removeWhere((other) => p.equals(other, path));
        final asset = file.asset;
        if (asset is! RemoteModelAssetSource || _pin(asset) == null) continue;
        pinnedFilenames.add(file.remote.fileName);
        if (paths.any((other) => p.equals(other, path))) {
          if (redirected.any((other) => p.equals(other, path))) {
            _failedSharedVerification.add(path);
            throw _sharedLoadMiss();
          }
          assets.add((
            owner: model,
            remote: file.remote,
            source: asset,
            isProjector: file.isProjector,
          ));
        }
      }
    }
    // A catalog revision changes its cache key even if the filename is stable.
    if (unrecognized.any(
      (path) => pinnedFilenames.any(
        (filename) => p.equals(p.basename(path), filename),
      ),
    )) {
      throw _sharedLoadMiss();
    }
    if (assets.isEmpty) return null;
    final store = await _sharedStore;
    if (store == null) throw _sharedLoadMiss();
    final token = llama.ModelDownloadCancelToken();
    if (cancelToken != null) {
      if (cancelToken.isCancelled) token.cancel();
      unawaited(cancelToken.whenCancel.then((_) => token.cancel()));
    }
    for (final file in assets) {
      await _verifySharedPinnedFile(
        store,
        file.owner,
        file.remote,
        file.source,
        isProjector: file.isProjector,
        cancelToken: token,
      );
    }
    final liteRtLm = assets.where((file) {
      return !file.isProjector &&
          llama.ModelFormat.fromPath(file.remote.fileName) ==
              llama.ModelFormat.liteRtLm;
    }).firstOrNull;
    if (liteRtLm == null) return null;

    // Native LiteRT-LM writes next to the weights without an explicit cache.
    try {
      final directory = await _applicationCacheDirectory();
      return p.join(directory.path, 'litert-lm', liteRtLm.remote.cacheKey);
    } catch (_) {
      throw llama.LlamaStateException(
        'The app cache is unavailable for LiteRT-LM. Make its cache directory '
        'writable and load the model again.',
      );
    }
  }

  Future<String> _resolvePath(FileSystemEntity entity) async {
    try {
      return await entity.resolveSymbolicLinks();
    } on FileSystemException {
      // Resolve existing parents even when the saved file was removed.
      final path = p.normalize(entity.path);
      final parent = p.dirname(path);
      return p.equals(path, parent)
          ? path
          : p.join(await _resolvePath(Directory(parent)), p.basename(path));
    }
  }

  String _sharedFilePath(String root, llama.ModelSource source) =>
      p.join(root, 'files', source.cacheDirectoryName, source.fileName);

  SharedModelIntegrityException
  _sharedLoadMiss() => SharedModelIntegrityException(
    'The shared model files could not be verified. Open Manage models and download them again.',
  );

  Future<FileStat?> _sharedFileStat(String path) async {
    final stat = await File(path).stat();
    return stat.type == FileSystemEntityType.file &&
            await FileSystemEntity.type(path, followLinks: false) ==
                FileSystemEntityType.file
        ? stat
        : null;
  }

  Future<void> _verifySharedPinnedFile(
    ModelStore store,
    llama.LlamaModel owner,
    llama.ModelSource remote,
    RemoteModelAssetSource source, {
    required bool isProjector,
    required llama.ModelDownloadCancelToken cancelToken,
  }) async {
    final path = _sharedFilePath(store.directory, remote);
    final pin = _pin(source)!;
    final requested = llama.LlamaModel(remote);
    final id = ModelStore.entryIdFor(requested);

    // A standalone projector is only a verification claim. The pair owns it.
    Future<ModelStoreEntry?> heldEntry() async =>
        (!isProjector ? await _sharedEntry(store, requested) : null) ??
        await _sharedEntry(store, owner);

    Future<bool> verifiedStamp(
      ModelStoreEntry held,
      FileStat stat,
      File? stamp,
    ) async {
      final entry = isProjector ? held.projector : held.model;
      if (!_matchesRecordedPin(entry, pin) ||
          !p.equals(path, entry!.filePath) ||
          !await _hasIntegrityStamp(path, stamp, stat, source, pin)) {
        return false;
      }
      final after = await _sharedFileStat(path);
      return after != null && _sameFileState(stat, after);
    }

    try {
      final initial = await _sharedFileStat(path);
      if (initial == null ||
          (source.sizeBytes != null && initial.size != source.sizeBytes)) {
        throw _sharedLoadMiss();
      }
      final stamp = await _privateSharedStamp(path);
      final held = await heldEntry();
      if (held == null) throw _sharedLoadMiss();
      if (await verifiedStamp(held, initial, stamp)) {
        _failedSharedVerification.remove(path);
        return;
      }

      await _sharedVerificationLocks.putIfAbsent(path, Lock.new).synchronized(
        () async {
          final current = await heldEntry();
          final latest = await _sharedFileStat(path);
          if (current == null || latest == null) throw _sharedLoadMiss();
          if (await verifiedStamp(current, latest, stamp)) return;

          // Dispatch the claim against the owned entry before touching its bytes.
          final temporary = current.id != id;
          final verified = await _ensureShared(
            store,
            requested,
            options: llama.ModelLoadOptions(
              cachePolicy: llama.ModelCachePolicy.cacheOnly,
              sha256: pin,
              cancelToken: cancelToken,
            ),
          );
          try {
            final after = await _sharedFileStat(path);
            if (after == null ||
                !_sameFileState(initial, after) ||
                !_matchesRecordedPin(verified.model, pin) ||
                !p.equals(path, verified.model.filePath)) {
              throw _sharedLoadMiss();
            }
            await _rememberVerifiedAsset(path, stamp, source, after, pin);
          } finally {
            if (temporary) await _releaseSupersededReference(store, id);
          }
        },
      );
      _failedSharedVerification.remove(path);
    } catch (error) {
      if (!cancelToken.isCancelled) _failedSharedVerification.add(path);
      if (error is SharedModelIntegrityException) rethrow;
      if (error is llama.LlamaStateException &&
          error.message.startsWith('No cached model is available')) {
        throw SharedModelIntegrityException(
          '${error.message} Open Manage models and download it again.',
        );
      }
      throw _sharedLoadMiss();
    }
  }

  Future<File?> _privateSharedStamp(String path) async {
    try {
      final directory = await _sharedIntegrityDirectory();
      final key = sha256.convert(utf8.encode(path));
      return File(
        p.join(directory.path, 'shared-model-integrity', '$key.json'),
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> _hasAnyLocalDownload(
    String modelsDir,
    DownloadableModel model,
  ) async {
    if (await _hasLocalDownload(modelsDir, model.modelSource)) return true;
    final projector = model.multimodalProjectorSource;
    return projector != null && await _hasLocalDownload(modelsDir, projector);
  }

  Future<bool> _hasLocalDownload(
    String modelsDir,
    ModelAssetSource source,
  ) async {
    final path = _assetPath(modelsDir, source);
    return await File(path).exists() || await File('$path.download').exists();
  }

  @override
  Future<Set<String>> getDownloadedModels(
    List<DownloadableModel> models,
  ) async {
    final dirPath = await getModelsDirectory();
    final Set<String> downloaded = {};

    for (final model in models) {
      final cacheState = await _modelCacheState(model, dirPath);
      if (cacheState.isReady) {
        downloaded.add(model.filename);
      }
    }

    return downloaded;
  }

  @override
  Future<ModelProfileCacheState> getModelCacheState(
    DownloadableModel model,
  ) async {
    final dirPath = await getModelsDirectory();
    return _modelCacheState(model, dirPath);
  }

  @override
  Future<void> downloadModel({
    required DownloadableModel model,
    required String modelsDir,
    required CancelToken cancelToken,
    required void Function(double progress) onProgress,
    Function(ModelDownloadProgress progress)? onProgressDetail,
    required Function(String filename) onSuccess,
    required Function(dynamic error) onError,
  }) async {
    final modelRemoteSource = model.modelSource is RemoteModelAssetSource
        ? model.modelSource as RemoteModelAssetSource
        : null;
    final mmprojRemoteSource =
        model.multimodalProjectorSource is RemoteModelAssetSource
        ? model.multimodalProjectorSource as RemoteModelAssetSource
        : null;
    final progressDispatcher = _ProgressDispatcher(
      onProgress: onProgress,
      onProgressDetail: onProgressDetail,
    );

    try {
      if (await _downloadToSharedStore(
        model: model,
        modelsDir: modelsDir,
        cancelToken: cancelToken,
        progress: progressDispatcher,
      )) {
        onSuccess(model.filename);
        return;
      }
      await _validateLocalSource(model.modelSource);
      final modelNeedsDownload =
          modelRemoteSource != null &&
          !await _isAssetAvailable(
            modelsDir,
            modelRemoteSource,
            role: ModelAssetRole.model,
          );

      final mmprojSource = model.multimodalProjectorSource;
      await _validateLocalSource(mmprojSource);
      final mmprojNeedsDownload =
          mmprojRemoteSource != null &&
          !await _isAssetAvailable(
            modelsDir,
            mmprojRemoteSource,
            role: ModelAssetRole.multimodalProjector,
          );

      final stageCount = [
        if (modelNeedsDownload) modelRemoteSource,
        if (mmprojNeedsDownload) mmprojRemoteSource,
      ].whereType<RemoteModelAssetSource>().length;
      final modelStageIndex = modelNeedsDownload ? 1 : 0;
      final mmprojStageIndex = mmprojNeedsDownload
          ? (modelNeedsDownload ? 2 : 1)
          : 0;
      final aggregate = ModelDownloadProgressTracker(
        includeMmproj: mmprojNeedsDownload,
        providedTotalBytes: _providedDownloadTotalBytes(
          model: model,
          modelSource: modelRemoteSource,
          modelNeedsDownload: modelNeedsDownload,
          mmprojSource: mmprojRemoteSource,
          mmprojNeedsDownload: mmprojNeedsDownload,
        ),
      );

      if (modelNeedsDownload) {
        final source = modelRemoteSource;
        final modelSavePath = _assetPath(modelsDir, source);
        await _downloadFileWithResume(
          source: source,
          savePath: modelSavePath,
          cancelToken: cancelToken,
          onProgress: (downloadedBytes, totalBytes, resumed) {
            aggregate.updateModel(downloadedBytes, totalBytes);
            progressDispatcher.emit(
              aggregate.buildProgress(
                stage: ModelDownloadStage.model,
                stageIndex: modelStageIndex,
                stageCount: stageCount,
                stageDownloadedBytes: downloadedBytes,
                stageTotalBytes: totalBytes,
                resumed: resumed,
              ),
            );
          },
        );
        await _verifyDownloadedRemoteAsset(modelsDir, source, cancelToken);
      }

      if (mmprojNeedsDownload) {
        final source = mmprojRemoteSource;
        final mmprojSavePath = _assetPath(modelsDir, source);
        await _downloadFileWithResume(
          source: source,
          savePath: mmprojSavePath,
          cancelToken: cancelToken,
          onProgress: (downloadedBytes, totalBytes, resumed) {
            aggregate.updateMmproj(downloadedBytes, totalBytes);
            progressDispatcher.emit(
              aggregate.buildProgress(
                stage: ModelDownloadStage.multimodalProjector,
                stageIndex: mmprojStageIndex,
                stageCount: stageCount,
                stageDownloadedBytes: downloadedBytes,
                stageTotalBytes: totalBytes,
                resumed: resumed,
              ),
            );
          },
        );
        await _verifyDownloadedRemoteAsset(modelsDir, source, cancelToken);
      }

      if (stageCount > 0) {
        progressDispatcher.emit(
          aggregate.finalProgress(stageCount: stageCount),
          force: true,
        );
      }

      onSuccess(model.filename);
    } catch (e) {
      onError(e);
    }
  }

  Future<ModelProfileCacheState> _modelCacheState(
    DownloadableModel model,
    String modelsDir,
  ) async {
    final modelSource = model.modelSource;
    final mmprojSource = model.multimodalProjectorSource;
    final profile = _sharedProfile(model);
    // Checking availability can discard an invalid partial.
    final hasLocal =
        profile != null &&
        await _hasAnyLocalDownload(modelsDir, profile.catalog);
    final localAvailable = await _isAssetAvailable(
      modelsDir,
      modelSource,
      role: ModelAssetRole.model,
    );
    final localProjectorAvailable =
        mmprojSource != null &&
        await _isAssetAvailable(
          modelsDir,
          mmprojSource,
          role: ModelAssetRole.multimodalProjector,
        );
    final sharedModel = hasLocal || localAvailable || localProjectorAvailable
        ? null
        : profile?.model;
    final store = sharedModel == null ? null : await _sharedStore;
    ModelStoreEntry? sharedEntry;
    if (sharedModel != null && store != null) {
      sharedEntry = await _sharedEntry(store, sharedModel);
      if (sharedEntry == null && sharedModel.projector != null) {
        sharedEntry = await _sharedEntry(
          store,
          llama.LlamaModel(sharedModel.source),
        );
      }
    }
    final references = [
      for (final reference
          in sharedEntry?.references ?? const <ModelStoreReference>[])
        reference.appId,
    ];
    final sharedProjector = sharedEntry?.projector;
    return ModelProfileCacheState(
      model: ModelAssetCacheState(
        role: ModelAssetRole.model,
        label: modelSource.displayName,
        isAvailable:
            localAvailable ||
            _sharedAssetAvailable(sharedEntry?.model, modelSource),
        sharedPath: sharedEntry?.model.filePath,
        downloadsToSharedStore: store != null,
        referencingApps: references,
      ),
      multimodalProjector: mmprojSource == null
          ? null
          : ModelAssetCacheState(
              role: ModelAssetRole.multimodalProjector,
              label: mmprojSource.displayName,
              isAvailable:
                  localProjectorAvailable ||
                  _sharedAssetAvailable(sharedProjector, mmprojSource),
              sharedPath: sharedProjector?.filePath,
              downloadsToSharedStore: store != null,
              referencingApps: sharedProjector == null ? const [] : references,
            ),
    );
  }

  int? _providedDownloadTotalBytes({
    required DownloadableModel model,
    required RemoteModelAssetSource? modelSource,
    required bool modelNeedsDownload,
    required RemoteModelAssetSource? mmprojSource,
    required bool mmprojNeedsDownload,
  }) {
    if (modelNeedsDownload && mmprojNeedsDownload && model.sizeBytes > 0) {
      return model.sizeBytes;
    }
    if (modelNeedsDownload) {
      return modelSource?.sizeBytes ??
          (model.sizeBytes > 0 ? model.sizeBytes : null);
    }
    if (mmprojNeedsDownload) {
      return mmprojSource?.sizeBytes;
    }
    return null;
  }

  Future<bool> _isAssetAvailable(
    String modelsDir,
    ModelAssetSource source, {
    required ModelAssetRole role,
  }) async {
    final path = _assetPath(modelsDir, source);
    if (source is RemoteModelAssetSource) {
      await _discardStalePartial(path, source);
    }
    final file = File(path);
    final partialFile = File('$path.download');
    if (!await file.exists()) {
      if (source is RemoteModelAssetSource) {
        await _clearVerifiedRemoteAsset(path);
      }
      return false;
    }
    if (await partialFile.exists()) {
      return false;
    }

    if (source is RemoteModelAssetSource && role == ModelAssetRole.model) {
      final legacyMeta = File('$path.meta');
      if (await legacyMeta.exists()) {
        return false;
      }
    }

    if (source is RemoteModelAssetSource &&
        !await _hasExpectedIntegrity(file, source)) {
      return false;
    }

    return true;
  }

  Future<bool> _hasExpectedIntegrity(
    File file,
    RemoteModelAssetSource source, {
    CancelToken? cancelToken,
  }) async {
    final expectedSha256 = source.sha256?.trim().toLowerCase();
    if (expectedSha256 == null || expectedSha256.isEmpty) {
      return true;
    }

    final stat = await file.stat();
    final expectedBytes = source.sizeBytes;
    if (expectedBytes != null && stat.size != expectedBytes) {
      await _clearVerifiedRemoteAsset(file.path);
      return false;
    }

    final stamp = _integrityStampFile(file.path);
    if (await _hasIntegrityStamp(
      file.path,
      stamp,
      stat,
      source,
      expectedSha256,
    )) {
      return true;
    }

    final String actualSha256;
    final FileStat verifiedStat;
    try {
      actualSha256 = (await _fileSha256(file, cancelToken)).toLowerCase();
      _throwIfCancelled(cancelToken, file.path);
      verifiedStat = await file.stat();
    } on FileSystemException {
      await _clearVerifiedRemoteAsset(file.path);
      return false;
    }
    if (!_sameFileState(stat, verifiedStat)) {
      await _clearVerifiedRemoteAsset(file.path);
      return false;
    }
    if (actualSha256 != expectedSha256) {
      await _clearVerifiedRemoteAsset(file.path);
      return false;
    }
    await _rememberVerifiedAsset(
      file.path,
      stamp,
      source,
      verifiedStat,
      actualSha256,
    );
    return true;
  }

  Future<bool> _hasIntegrityStamp(
    String path,
    File? stamp,
    FileStat stat,
    RemoteModelAssetSource source,
    String pin,
  ) async {
    final cached = _verifiedRemoteAssets[path];
    if (cached != null && cached.matches(stat, source, pin)) return true;
    if (stamp == null) return false;
    final persisted = await _readVerifiedRemoteAsset(stamp);
    if (persisted == null || !persisted.matches(stat, source, pin)) {
      return false;
    }
    _verifiedRemoteAssets[path] = persisted;
    return true;
  }

  Future<void> _rememberVerifiedAsset(
    String path,
    File? stamp,
    RemoteModelAssetSource source,
    FileStat verifiedStat,
    String digest,
  ) async {
    final verified = _VerifiedRemoteAsset(
      sourceCacheKey: source.cacheKey,
      size: verifiedStat.size,
      modifiedMicros: verifiedStat.modified.microsecondsSinceEpoch,
      changedMicros: verifiedStat.changed.microsecondsSinceEpoch,
      sha256: digest,
    );
    _verifiedRemoteAssets[path] = verified;
    if (stamp != null) await _persistVerifiedRemoteAsset(stamp, verified);
  }

  bool _sameFileState(FileStat first, FileStat second) {
    return first.size == second.size &&
        first.modified == second.modified &&
        first.changed == second.changed;
  }

  File _integrityStampFile(String path) {
    return File('$path.llamadart-integrity.json');
  }

  Future<_VerifiedRemoteAsset?> _readVerifiedRemoteAsset(File file) async {
    final stamp = await _readJsonMap(file);
    if (stamp == null || stamp['version'] != _integrityStampVersion) {
      return null;
    }
    try {
      return _VerifiedRemoteAsset.fromJson(stamp);
    } on Object {
      return null;
    }
  }

  Future<void> _persistVerifiedRemoteAsset(
    File file,
    _VerifiedRemoteAsset verified,
  ) async {
    try {
      await file.parent.create(recursive: true);
      await _writeJsonAtomically(file, {
        'version': _integrityStampVersion,
        ...verified.toJson(),
      });
    } catch (_) {
      // The stamp is an optimization only. A future process can safely hash
      // the artifact again if metadata cannot be persisted.
    }
  }

  Future<void> _clearVerifiedRemoteAsset(String path) async {
    _verifiedRemoteAssets.remove(path);
    await _deleteIfExists(_integrityStampFile(path));
  }

  Future<void> _verifyDownloadedRemoteAsset(
    String modelsDir,
    RemoteModelAssetSource source,
    CancelToken cancelToken,
  ) async {
    final expectedSha256 = source.sha256?.trim();
    if (expectedSha256 == null || expectedSha256.isEmpty) {
      return;
    }
    final file = File(_assetPath(modelsDir, source));
    if (await file.exists() &&
        await _hasExpectedIntegrity(file, source, cancelToken: cancelToken)) {
      return;
    }
    if (await file.exists()) {
      await file.delete();
    }
    await _clearVerifiedRemoteAsset(file.path);
    throw StateError(
      'SHA-256 verification failed for ${source.displayName}. '
      'The incomplete download was discarded; retry the download.',
    );
  }

  String _assetPath(String modelsDir, ModelAssetSource source) {
    if (source is LocalModelAssetSource) {
      return source.path;
    }
    return p.join(modelsDir, (source as RemoteModelAssetSource).filename);
  }

  Future<void> _validateLocalSource(ModelAssetSource? source) async {
    if (source is! LocalModelAssetSource) {
      return;
    }
    if (!await File(source.path).exists()) {
      throw FileSystemException(
        'Local model asset does not exist',
        source.path,
      );
    }
  }

  File _downloadProvenanceFile(String path) {
    return File('$path.download.source.json');
  }

  Future<_DownloadProvenance?> _discardStalePartial(
    String savePath,
    RemoteModelAssetSource source,
  ) async {
    final tempFile = File('$savePath.download');
    final provenanceFile = _downloadProvenanceFile(savePath);
    if (!await tempFile.exists()) {
      await _deleteIfExists(provenanceFile);
      return null;
    }

    final provenance = await _readDownloadProvenance(provenanceFile);
    final partialLength = await tempFile.length();
    if (provenance == null ||
        !provenance.matchesSource(source) ||
        provenance.partialIsInvalid(partialLength)) {
      await tempFile.delete();
      await _deleteIfExists(provenanceFile);
      return null;
    }
    return provenance;
  }

  Future<_DownloadProvenance?> _readDownloadProvenance(File file) async {
    final data = await _readJsonMap(file);
    if (data == null || data['version'] != _downloadProvenanceVersion) {
      return null;
    }
    try {
      return _DownloadProvenance.fromJson(data);
    } on Object {
      return null;
    }
  }

  Future<void> _writeDownloadProvenance(
    String savePath,
    _DownloadProvenance provenance,
  ) async {
    await _writeJsonAtomically(_downloadProvenanceFile(savePath), {
      'version': _downloadProvenanceVersion,
      ...provenance.toJson(),
    });
  }

  Future<Map<String, Object?>?> _readJsonMap(File file) async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return null;
      }
      return decoded.map(
        (key, value) => MapEntry(key.toString(), value as Object?),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeJsonAtomically(
    File destination,
    Map<String, Object?> data,
  ) async {
    await destination.parent.create(recursive: true);
    final temporary = File(
      '${destination.path}.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await temporary.writeAsString(jsonEncode(data), flush: true);
      if (await destination.exists()) {
        await destination.delete();
      }
      await temporary.rename(destination.path);
    } finally {
      await _deleteIfExists(temporary);
    }
  }

  Future<void> _deleteIfExists(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      // Cleanup is best effort. Callers still validate metadata before reuse.
    }
  }

  Future<void> _downloadFileWithResume({
    required RemoteModelAssetSource source,
    required String savePath,
    required CancelToken cancelToken,
    required void Function(int downloadedBytes, int? totalBytes, bool resumed)
    onProgress,
  }) async {
    final existingProvenance = await _discardStalePartial(savePath, source);
    if (existingProvenance == null) {
      await _writeDownloadProvenance(
        savePath,
        _DownloadProvenance.fromSource(source),
      );
    }
    var completed = false;
    var retryIndex = 0;
    try {
      while (true) {
        try {
          await _downloadFile(
            source: source,
            savePath: savePath,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
          completed = true;
          break;
        } catch (error) {
          if (cancelToken.isCancelled ||
              retryIndex >= _retryDelays.length ||
              !_isRetryableDownloadError(error)) {
            rethrow;
          }
          await _waitForRetry(
            _retryDelays[retryIndex],
            cancelToken,
            source.filename,
          );
          retryIndex++;
        }
      }
    } finally {
      if (completed) {
        await _deleteIfExists(_downloadProvenanceFile(savePath));
      }
    }
  }

  Future<void> _downloadFile({
    required RemoteModelAssetSource source,
    required String savePath,
    required CancelToken cancelToken,
    required void Function(int downloadedBytes, int? totalBytes, bool resumed)
    onProgress,
  }) async {
    final tempFile = File('$savePath.download');
    var allowResume = true;

    final canTryParallel =
        _enableParallelRangeDownloads && !await tempFile.exists();
    if (canTryParallel) {
      final probe = await _probeRemoteFile(
        url: source.url,
        cancelToken: cancelToken,
      );
      if (probe != null && probe.supportsRanges) {
        final totalBytes = probe.contentLength;
        final canBindRepresentation =
            probe.validator != null ||
            _hasCryptographicOrImmutableSafety(source);
        if (totalBytes != null &&
            totalBytes >= _parallelThresholdBytes &&
            canBindRepresentation) {
          await _writeDownloadProvenance(
            savePath,
            _DownloadProvenance.fromSource(source).withRepresentation(
              validator: probe.validator,
              totalBytes: totalBytes,
            ),
          );
          final completed = await _downloadFileInParallel(
            url: source.url,
            savePath: savePath,
            totalBytes: totalBytes,
            validator: probe.validator,
            cancelToken: cancelToken,
            onProgress: onProgress,
          );
          if (completed) {
            return;
          }
        }
      }
    }

    while (true) {
      final provenance = await _readDownloadProvenance(
        _downloadProvenanceFile(savePath),
      );
      final candidateStartByte = allowResume && await tempFile.exists()
          ? await tempFile.length()
          : 0;
      final canResume =
          candidateStartByte > 0 &&
          provenance != null &&
          provenance.canAttemptResume(
            source,
            partialLength: candidateStartByte,
          );
      final startByte = canResume ? candidateStartByte : 0;
      if (candidateStartByte > 0 && !canResume) {
        await tempFile.delete();
      }
      final headers = _requestHeaders(
        rangeStart: startByte > 0 ? startByte : null,
        ifRange: startByte > 0 ? provenance?.validator?.value : null,
      );

      final response = await _dio.get<ResponseBody>(
        source.url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: headers.isEmpty ? null : headers,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 500,
        ),
      );

      final statusCode = response.statusCode ?? HttpStatus.internalServerError;
      if (statusCode == HttpStatus.requestedRangeNotSatisfiable &&
          startByte > 0 &&
          await tempFile.exists()) {
        final unsatisfiedTotal = _parseUnsatisfiedContentRangeTotal(
          response.headers.value('content-range'),
        );
        final validatorMatches = _responseValidatorMatches(
          response.headers,
          provenance?.validator,
        );
        final hasIndependentCompletionProof =
            provenance?.validator != null ||
            (provenance?.expectedSha256?.isNotEmpty ?? false);
        var canTrustCompletePartial =
            unsatisfiedTotal == startByte &&
            provenance != null &&
            provenance.totalBytes == startByte &&
            hasIndependentCompletionProof &&
            provenance.canAttemptResume(source, partialLength: startByte) &&
            validatorMatches;
        final expectedSha256 = provenance?.expectedSha256;
        if (canTrustCompletePartial &&
            expectedSha256 != null &&
            expectedSha256.isNotEmpty) {
          canTrustCompletePartial =
              (await _fileSha256(tempFile, cancelToken)).toLowerCase() ==
              expectedSha256;
        }
        if (canTrustCompletePartial) {
          final finalFile = File(savePath);
          if (await finalFile.exists()) {
            await finalFile.delete();
          }
          await tempFile.rename(savePath);
          onProgress(startByte, startByte, true);
          return;
        }
        await tempFile.delete();
        await _writeDownloadProvenance(
          savePath,
          _DownloadProvenance.fromSource(source),
        );
        allowResume = false;
        continue;
      }

      if (statusCode >= HttpStatus.badRequest) {
        throw DioException.badResponse(
          statusCode: statusCode,
          requestOptions: response.requestOptions,
          response: response,
        );
      }

      final contentRange = _parseContentRange(
        response.headers.value('content-range'),
      );
      final canAppend =
          startByte > 0 &&
          statusCode == HttpStatus.partialContent &&
          contentRange != null &&
          contentRange.start == startByte &&
          _responseValidatorMatches(response.headers, provenance?.validator) &&
          _responseTotalMatches(contentRange.total, provenance?.knownTotal);

      if (startByte == 0) {
        final responseTotal = _resolveTotalBytes(
          headers: response.headers,
          statusCode: statusCode,
          startByte: 0,
        );
        final responseValidator = _preferredResponseValidator(response.headers);
        await _writeDownloadProvenance(
          savePath,
          _DownloadProvenance.fromSource(source).withRepresentation(
            validator: responseValidator,
            totalBytes: responseTotal,
          ),
        );
      }

      if (startByte > 0 && !canAppend) {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }

        if (statusCode == HttpStatus.ok) {
          await _writeDownloadProvenance(
            savePath,
            _DownloadProvenance.fromSource(source).withRepresentation(
              validator: _preferredResponseValidator(response.headers),
              totalBytes: _resolveTotalBytes(
                headers: response.headers,
                statusCode: statusCode,
                startByte: 0,
              ),
            ),
          );
          await _consumeResponseBody(
            tempFile: tempFile,
            finalPath: savePath,
            response: response,
            startByte: 0,
            expectedTotalBytes: provenance?.knownTotal ?? source.sizeBytes,
            append: false,
            resumed: false,
            onProgress: onProgress,
          );
          return;
        }

        allowResume = false;
        await _writeDownloadProvenance(
          savePath,
          _DownloadProvenance.fromSource(source),
        );
        continue;
      }

      await _consumeResponseBody(
        tempFile: tempFile,
        finalPath: savePath,
        response: response,
        startByte: canAppend ? startByte : 0,
        expectedTotalBytes: provenance?.knownTotal ?? source.sizeBytes,
        append: canAppend,
        resumed: canAppend,
        onProgress: onProgress,
      );
      return;
    }
  }

  Future<void> _consumeResponseBody({
    required File tempFile,
    required String finalPath,
    required Response<ResponseBody> response,
    required int startByte,
    required int? expectedTotalBytes,
    required bool append,
    required bool resumed,
    required void Function(int downloadedBytes, int? totalBytes, bool resumed)
    onProgress,
  }) async {
    final body = response.data;
    if (body == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        message: 'Download stream was empty for $finalPath',
      );
    }

    final responseTotalBytes = _resolveTotalBytes(
      headers: response.headers,
      statusCode: response.statusCode ?? HttpStatus.ok,
      startByte: startByte,
    );
    final normalizedExpectedTotal =
        expectedTotalBytes != null && expectedTotalBytes > 0
        ? expectedTotalBytes
        : null;
    final totalBytes = responseTotalBytes ?? normalizedExpectedTotal;

    var downloadedBytes = startByte;
    final sink = tempFile.openWrite(
      mode: append ? FileMode.append : FileMode.write,
    );
    onProgress(downloadedBytes, totalBytes, resumed);

    try {
      await for (final chunk in body.stream) {
        downloadedBytes += chunk.length;
        sink.add(chunk);
        onProgress(downloadedBytes, totalBytes, resumed);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    if (totalBytes != null && downloadedBytes != totalBytes) {
      throw DioException(
        requestOptions: response.requestOptions,
        type: DioExceptionType.connectionError,
        message:
            'Download stream ended at $downloadedBytes of $totalBytes bytes.',
      );
    }

    final finalFile = File(finalPath);
    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await tempFile.rename(finalPath);
  }

  bool _isRetryableDownloadError(Object error) {
    if (error is SocketException || error is HttpException) {
      return true;
    }
    if (error is! DioException) {
      return false;
    }
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return true;
      case DioExceptionType.badResponse:
        final statusCode = error.response?.statusCode;
        return statusCode == HttpStatus.requestTimeout ||
            statusCode == HttpStatus.tooManyRequests ||
            (statusCode != null && statusCode >= 500 && statusCode < 600);
      case DioExceptionType.unknown:
        return error.error is SocketException || error.error is HttpException;
      case DioExceptionType.badCertificate:
      case DioExceptionType.cancel:
        return false;
    }
  }

  Future<void> _waitForRetry(
    Duration delay,
    CancelToken cancelToken,
    String filename,
  ) async {
    if (cancelToken.isCancelled) {
      throw _cancelledDownload(filename);
    }
    await Future.any<void>([
      Future<void>.delayed(delay),
      cancelToken.whenCancel.then<void>((_) {}),
    ]);
    if (cancelToken.isCancelled) {
      throw _cancelledDownload(filename);
    }
  }

  static void _throwIfCancelled(CancelToken? cancelToken, String filename) {
    if (cancelToken?.isCancelled ?? false) {
      throw _cancelledDownload(filename);
    }
  }

  static DioException _cancelledDownload(String filename) => DioException(
    requestOptions: RequestOptions(path: filename),
    type: DioExceptionType.cancel,
    message: 'Model download was cancelled.',
  );

  Future<_RemoteFileProbe?> _probeRemoteFile({
    required String url,
    required CancelToken cancelToken,
  }) async {
    try {
      final headers = _requestHeaders();
      final response = await _dio.head<void>(
        url,
        cancelToken: cancelToken,
        options: Options(
          headers: headers.isEmpty ? null : headers,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 500,
        ),
      );

      final statusCode = response.statusCode ?? HttpStatus.internalServerError;
      if (statusCode >= HttpStatus.badRequest) {
        return null;
      }

      final contentLength = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      final acceptRanges = (response.headers.value('accept-ranges') ?? '')
          .toLowerCase();
      return _RemoteFileProbe(
        contentLength: contentLength,
        supportsRanges: acceptRanges.contains('bytes'),
        validator: _preferredResponseValidator(response.headers),
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> _downloadFileInParallel({
    required String url,
    required String savePath,
    required int totalBytes,
    required _HttpRepresentationValidator? validator,
    required CancelToken cancelToken,
    required void Function(int downloadedBytes, int? totalBytes, bool resumed)
    onProgress,
  }) async {
    final partCount = _parallelPartCount(totalBytes);
    final ranges = _buildRanges(totalBytes, partCount);
    final partFiles = <File>[
      for (var i = 0; i < ranges.length; i++) File('$savePath.part$i.download'),
    ];
    final partDownloaded = List<int>.filled(ranges.length, 0);
    final tempFile = File('$savePath.download');

    void emitProgress() {
      final downloadedBytes = partDownloaded.fold<int>(0, (sum, n) => sum + n);
      onProgress(downloadedBytes, totalBytes, false);
    }

    emitProgress();

    try {
      await Future.wait([
        for (var i = 0; i < ranges.length; i++)
          _downloadRangePart(
            url: url,
            range: ranges[i],
            totalBytes: totalBytes,
            validator: validator,
            output: partFiles[i],
            cancelToken: cancelToken,
            onProgress: (received) {
              partDownloaded[i] = received;
              emitProgress();
            },
          ),
      ], eagerError: true);
    } on _ParallelRangeUnsupportedException {
      await _cleanupFiles(partFiles);
      return false;
    } catch (error) {
      final isCancel =
          error is DioException && error.type == DioExceptionType.cancel;
      if (isCancel) {
        await _persistContiguousPrefix(
          tempFile: tempFile,
          partFiles: partFiles,
          ranges: ranges,
        );
      }
      await _cleanupFiles(partFiles);
      if (!isCancel && await tempFile.exists()) {
        await tempFile.delete();
      }
      rethrow;
    }

    final sink = tempFile.openWrite(mode: FileMode.write);
    try {
      for (final partFile in partFiles) {
        await sink.addStream(partFile.openRead());
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    await _cleanupFiles(partFiles);

    final finalFile = File(savePath);
    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await tempFile.rename(savePath);
    onProgress(totalBytes, totalBytes, false);
    return true;
  }

  Future<void> _downloadRangePart({
    required String url,
    required _ByteRange range,
    required int totalBytes,
    required _HttpRepresentationValidator? validator,
    required File output,
    required CancelToken cancelToken,
    required void Function(int receivedBytes) onProgress,
  }) async {
    final headers = _requestHeaders();
    headers['range'] = 'bytes=${range.start}-${range.end}';
    if (validator != null) {
      headers['if-range'] = validator.value;
    }

    final response = await _dio.get<ResponseBody>(
      url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        headers: headers,
        validateStatus: (status) =>
            status != null && status >= 200 && status < 500,
      ),
    );

    final statusCode = response.statusCode ?? HttpStatus.internalServerError;
    if (statusCode >= HttpStatus.badRequest) {
      throw DioException.badResponse(
        statusCode: statusCode,
        requestOptions: response.requestOptions,
        response: response,
      );
    }

    if (statusCode != HttpStatus.partialContent) {
      throw const _ParallelRangeUnsupportedException();
    }

    final contentRange = _parseContentRange(
      response.headers.value('content-range'),
    );
    if (contentRange == null ||
        contentRange.start != range.start ||
        contentRange.end > range.end ||
        contentRange.total != totalBytes ||
        !_responseValidatorMatches(response.headers, validator)) {
      throw const _ParallelRangeUnsupportedException();
    }

    final body = response.data;
    if (body == null) {
      throw DioException(
        requestOptions: response.requestOptions,
        message: 'Range stream was empty for ${output.path}',
      );
    }

    var receivedBytes = 0;
    final sink = output.openWrite(mode: FileMode.write);
    onProgress(receivedBytes);
    try {
      await for (final chunk in body.stream) {
        receivedBytes += chunk.length;
        if (receivedBytes > range.length) {
          throw Exception(
            'Range overflow ${range.start}-${range.end}: '
            '$receivedBytes/${range.length}',
          );
        }
        sink.add(chunk);
        onProgress(receivedBytes);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    if (receivedBytes < range.length) {
      throw Exception(
        'Incomplete range download ${range.start}-${range.end}: '
        '$receivedBytes/${range.length}',
      );
    }
  }

  Future<void> _persistContiguousPrefix({
    required File tempFile,
    required List<File> partFiles,
    required List<_ByteRange> ranges,
  }) async {
    final sink = tempFile.openWrite(mode: FileMode.write);
    try {
      for (var i = 0; i < partFiles.length; i++) {
        final partFile = partFiles[i];
        if (!await partFile.exists()) {
          break;
        }

        final expectedLength = ranges[i].length;
        final availableLength = await partFile.length();
        if (availableLength <= 0) {
          break;
        }

        final copyLength = availableLength >= expectedLength
            ? expectedLength
            : availableLength;
        await sink.addStream(partFile.openRead(0, copyLength));

        if (availableLength < expectedLength) {
          break;
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    if (await tempFile.exists() && await tempFile.length() == 0) {
      await tempFile.delete();
    }
  }

  Future<void> _cleanupFiles(List<File> files) async {
    for (final file in files) {
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  List<_ByteRange> _buildRanges(int totalBytes, int partCount) {
    final ranges = <_ByteRange>[];
    final chunkSize = (totalBytes / partCount).ceil();
    var start = 0;

    for (var i = 0; i < partCount; i++) {
      var end = start + chunkSize - 1;
      if (i == partCount - 1 || end >= totalBytes) {
        end = totalBytes - 1;
      }
      if (start >= totalBytes) {
        break;
      }
      ranges.add(_ByteRange(start: start, end: end));
      start = end + 1;
    }

    return ranges;
  }

  int _parallelPartCount(int totalBytes) {
    if (totalBytes >= 2 * 1024 * 1024 * 1024) {
      return _parallelMaxParts;
    }
    if (totalBytes >= 1024 * 1024 * 1024) {
      return 3;
    }
    return 2;
  }

  int? _resolveTotalBytes({
    required Headers headers,
    required int statusCode,
    required int startByte,
  }) {
    final contentRange = _parseContentRange(headers.value('content-range'));
    if (contentRange?.total != null) {
      return contentRange!.total;
    }

    final contentLength = int.tryParse(
      headers.value(Headers.contentLengthHeader) ?? '',
    );
    if (contentLength == null || contentLength < 0) {
      return null;
    }

    if (statusCode == HttpStatus.partialContent && startByte > 0) {
      return startByte + contentLength;
    }
    return contentLength;
  }

  bool _hasCryptographicOrImmutableSafety(RemoteModelAssetSource source) {
    final expectedSha256 = source.sha256?.trim();
    if (expectedSha256 != null && expectedSha256.isNotEmpty) {
      return true;
    }
    final uri = Uri.tryParse(source.url);
    if (uri == null) {
      return false;
    }
    final segments = uri.pathSegments;
    final resolveIndex = segments.indexOf('resolve');
    if (resolveIndex < 0 || resolveIndex + 1 >= segments.length) {
      return false;
    }
    final revision = segments[resolveIndex + 1];
    return RegExp(r'^[0-9a-fA-F]{40,64}$').hasMatch(revision);
  }

  _HttpRepresentationValidator? _preferredResponseValidator(Headers headers) {
    final etag = headers.value(HttpHeaders.etagHeader)?.trim();
    if (etag != null &&
        etag.isNotEmpty &&
        !etag.toUpperCase().startsWith('W/')) {
      return _HttpRepresentationValidator(
        kind: _HttpValidatorKind.strongEtag,
        value: etag,
      );
    }
    final lastModified = headers.value(HttpHeaders.lastModifiedHeader)?.trim();
    if (lastModified != null && lastModified.isNotEmpty) {
      return _HttpRepresentationValidator(
        kind: _HttpValidatorKind.lastModified,
        value: lastModified,
      );
    }
    return null;
  }

  bool _responseValidatorMatches(
    Headers headers,
    _HttpRepresentationValidator? expected,
  ) {
    if (expected == null) {
      return true;
    }
    final actual = switch (expected.kind) {
      _HttpValidatorKind.strongEtag =>
        headers.value(HttpHeaders.etagHeader)?.trim(),
      _HttpValidatorKind.lastModified =>
        headers.value(HttpHeaders.lastModifiedHeader)?.trim(),
    };
    return actual == expected.value;
  }

  bool _responseTotalMatches(int? actual, int? expected) {
    return expected == null || actual == expected;
  }

  int? _parseUnsatisfiedContentRangeTotal(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    final match = RegExp(r'^bytes\s+\*/(\d+)$').firstMatch(raw);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  _ContentRange? _parseContentRange(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }

    final match = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$').firstMatch(raw);
    if (match == null) {
      return null;
    }

    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final totalToken = match.group(3);
    final total = totalToken == null || totalToken == '*'
        ? null
        : int.tryParse(totalToken);

    if (start == null || end == null) {
      return null;
    }
    return _ContentRange(start: start, end: end, total: total);
  }

  @override
  Future<void> deleteModel(
    String modelsDir,
    DownloadableModel model, {
    bool removeAllCopies = false,
  }) async {
    final profile = _sharedProfile(model);
    final localProfile = profile?.catalog ?? model;
    final hasLocal =
        profile != null && await _hasAnyLocalDownload(modelsDir, localProfile);
    final sharedModel = !removeAllCopies && hasLocal ? null : profile?.model;
    final store = sharedModel == null ? null : await _sharedStore;

    (FileSystemException, StackTrace)? localFailure;
    if (store == null || removeAllCopies) {
      for (final source in [
        localProfile.modelSource,
        ?localProfile.multimodalProjectorSource,
      ]) {
        try {
          await _deleteCachedAsset(modelsDir, source);
        } on FileSystemException catch (error, stack) {
          localFailure ??= (error, stack);
        }
      }
    }

    if (store != null && sharedModel != null) {
      await _withSharedFileChanges(store, sharedModel, () async {
        final candidates = {
          ModelStore.entryIdFor(sharedModel),
          if (sharedModel.projector != null)
            ModelStore.entryIdFor(llama.LlamaModel(sharedModel.source)),
          // A process can exit after recording a standalone verification claim.
          if (sharedModel.projector != null &&
              _pin(localProfile.multimodalProjectorSource) != null)
            ModelStore.entryIdFor(llama.LlamaModel(sharedModel.projector!)),
        };
        (Object, StackTrace)? failure;
        // Incomplete entries have references but do not appear in entries().
        for (final id in candidates) {
          try {
            await store.release(id);
          } catch (error, stack) {
            if (error is! FileSystemException &&
                error is! llama.ModelCacheEntryInUseException) {
              rethrow;
            }
            failure ??= (error, stack);
          }
        }
        if (failure case (final error, final stack)) {
          Error.throwWithStackTrace(error, stack);
        }
      });
    }
    if (localFailure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<void> _deleteCachedAsset(
    String modelsDir,
    ModelAssetSource source,
  ) async {
    if (source is LocalModelAssetSource) {
      return;
    }

    final path = _assetPath(modelsDir, source);
    await _clearVerifiedRemoteAsset(path);
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }

    final tempFile = File('$path.download');
    if (await tempFile.exists()) {
      await tempFile.delete();
    }

    await _deleteIfExists(_downloadProvenanceFile(path));

    final legacyMeta = File('$path.meta');
    if (await legacyMeta.exists()) {
      await legacyMeta.delete();
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest =>
      _digest ?? (throw StateError('SHA-256 conversion did not complete.'));

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}

class _ContentRange {
  final int start;
  final int end;
  final int? total;

  const _ContentRange({
    required this.start,
    required this.end,
    required this.total,
  });
}

class _RemoteFileProbe {
  final int? contentLength;
  final bool supportsRanges;
  final _HttpRepresentationValidator? validator;

  const _RemoteFileProbe({
    required this.contentLength,
    required this.supportsRanges,
    required this.validator,
  });
}

enum _HttpValidatorKind { strongEtag, lastModified }

class _HttpRepresentationValidator {
  final _HttpValidatorKind kind;
  final String value;

  const _HttpRepresentationValidator({required this.kind, required this.value});

  factory _HttpRepresentationValidator.fromJson(Map<String, Object?> data) {
    return _HttpRepresentationValidator(
      kind: _HttpValidatorKind.values.byName(data['kind'] as String),
      value: data['value'] as String,
    );
  }

  Map<String, Object?> toJson() => {'kind': kind.name, 'value': value};
}

class _ByteRange {
  final int start;
  final int end;

  const _ByteRange({required this.start, required this.end});

  int get length => end - start + 1;
}

class _ParallelRangeUnsupportedException implements Exception {
  const _ParallelRangeUnsupportedException();
}

class _VerifiedRemoteAsset {
  final String sourceCacheKey;
  final int size;
  final int modifiedMicros;
  final int changedMicros;
  final String sha256;

  const _VerifiedRemoteAsset({
    required this.sourceCacheKey,
    required this.size,
    required this.modifiedMicros,
    required this.changedMicros,
    required this.sha256,
  });

  factory _VerifiedRemoteAsset.fromJson(Map<String, Object?> data) {
    return _VerifiedRemoteAsset(
      sourceCacheKey: data['sourceCacheKey'] as String,
      size: data['size'] as int,
      modifiedMicros: data['modifiedMicros'] as int,
      changedMicros: data['changedMicros'] as int,
      sha256: data['sha256'] as String,
    );
  }

  bool matches(
    FileStat stat,
    RemoteModelAssetSource source,
    String expectedSha256,
  ) {
    return sourceCacheKey == source.cacheKey &&
        size == stat.size &&
        modifiedMicros == stat.modified.microsecondsSinceEpoch &&
        changedMicros == stat.changed.microsecondsSinceEpoch &&
        sha256 == expectedSha256;
  }

  Map<String, Object?> toJson() => {
    'sourceCacheKey': sourceCacheKey,
    'size': size,
    'modifiedMicros': modifiedMicros,
    'changedMicros': changedMicros,
    'sha256': sha256,
  };
}

class _DownloadProvenance {
  final String sourceCacheKey;
  final String? expectedSha256;
  final int? expectedSizeBytes;
  final _HttpRepresentationValidator? validator;
  final int? totalBytes;

  const _DownloadProvenance({
    required this.sourceCacheKey,
    required this.expectedSha256,
    required this.expectedSizeBytes,
    required this.validator,
    required this.totalBytes,
  });

  factory _DownloadProvenance.fromSource(RemoteModelAssetSource source) {
    return _DownloadProvenance(
      sourceCacheKey: source.cacheKey,
      expectedSha256: source.sha256?.trim().toLowerCase(),
      expectedSizeBytes: source.sizeBytes,
      validator: null,
      totalBytes: null,
    );
  }

  factory _DownloadProvenance.fromJson(Map<String, Object?> data) {
    return _DownloadProvenance(
      sourceCacheKey: data['sourceCacheKey'] as String,
      expectedSha256: data['expectedSha256'] as String?,
      expectedSizeBytes: data['expectedSizeBytes'] as int?,
      validator: data['validator'] is Map
          ? _HttpRepresentationValidator.fromJson(
              (data['validator'] as Map).map(
                (key, value) => MapEntry(key.toString(), value as Object?),
              ),
            )
          : null,
      totalBytes: data['totalBytes'] as int?,
    );
  }

  bool matchesSource(RemoteModelAssetSource source) {
    final expected = _DownloadProvenance.fromSource(source);
    return sourceCacheKey == expected.sourceCacheKey &&
        expectedSha256 == expected.expectedSha256 &&
        expectedSizeBytes == expected.expectedSizeBytes;
  }

  bool partialIsInvalid(int partialLength) {
    final total = knownTotal;
    return partialLength <= 0 || (total != null && partialLength > total);
  }

  bool canAttemptResume(
    RemoteModelAssetSource source, {
    required int partialLength,
  }) {
    if (!matchesSource(source) || partialIsInvalid(partialLength)) {
      return false;
    }
    if (knownTotal == null) {
      return false;
    }
    return validator != null ||
        (expectedSha256?.isNotEmpty ?? false) ||
        _isImmutableRevision(source.url);
  }

  int? get knownTotal => totalBytes ?? expectedSizeBytes;

  _DownloadProvenance withRepresentation({
    required _HttpRepresentationValidator? validator,
    required int? totalBytes,
  }) {
    return _DownloadProvenance(
      sourceCacheKey: sourceCacheKey,
      expectedSha256: expectedSha256,
      expectedSizeBytes: expectedSizeBytes,
      validator: validator,
      totalBytes: totalBytes,
    );
  }

  static bool _isImmutableRevision(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      return false;
    }
    final segments = uri.pathSegments;
    final resolveIndex = segments.indexOf('resolve');
    if (resolveIndex < 0 || resolveIndex + 1 >= segments.length) {
      return false;
    }
    return RegExp(r'^[0-9a-fA-F]{40,64}$').hasMatch(segments[resolveIndex + 1]);
  }

  Map<String, Object?> toJson() => {
    'sourceCacheKey': sourceCacheKey,
    'expectedSha256': expectedSha256,
    'expectedSizeBytes': expectedSizeBytes,
    'validator': validator?.toJson(),
    'totalBytes': totalBytes,
  };
}

class _ProgressDispatcher {
  static const Duration _minimumEmitInterval = Duration(milliseconds: 140);
  static const double _minimumProgressDelta = 0.005;

  final void Function(double progress) onProgress;
  final Function(ModelDownloadProgress progress)? onProgressDetail;

  DateTime? _lastEmitAt;
  double _lastProgress = -1.0;

  _ProgressDispatcher({required this.onProgress, this.onProgressDetail});

  void emit(ModelDownloadProgress progress, {bool force = false}) {
    final now = DateTime.now();
    final nextProgress = progress.overallProgress.clamp(0.0, 1.0);
    final isFinal = nextProgress >= 1.0;
    final progressDelta = (nextProgress - _lastProgress).abs();
    final enoughTimeElapsed =
        _lastEmitAt == null ||
        now.difference(_lastEmitAt!) >= _minimumEmitInterval;
    final shouldEmit =
        force ||
        _lastEmitAt == null ||
        enoughTimeElapsed ||
        progressDelta >= _minimumProgressDelta ||
        isFinal;
    if (!shouldEmit) {
      return;
    }

    _lastEmitAt = now;
    _lastProgress = nextProgress;

    final normalized = ModelDownloadProgress(
      overallProgress: nextProgress,
      downloadedBytes: progress.downloadedBytes,
      totalBytes: progress.totalBytes,
      stage: progress.stage,
      stageIndex: progress.stageIndex,
      stageCount: progress.stageCount,
      stageDownloadedBytes: progress.stageDownloadedBytes,
      stageTotalBytes: progress.stageTotalBytes,
      resumed: progress.resumed,
    );

    onProgress(nextProgress);
    onProgressDetail?.call(normalized);
  }
}

final _chatModelService = ModelServiceIO(
  sharedDirectory: _sharedModelsDirectory,
);

ModelService createModelService() => _chatModelService;

Future<String?> _sharedModelsDirectory() async {
  if (!Platform.isLinux && !Platform.isWindows) return null;
  return p.join(
    p.dirname(llama.DefaultModelDownloadManager.defaultSharedCacheDirectory()),
    'model-store',
  );
}
