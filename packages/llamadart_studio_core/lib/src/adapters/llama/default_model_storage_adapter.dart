import 'dart:async';

import 'package:llamadart/llamadart.dart';

import '../../domain/curated_model_catalog.dart';
import '../../domain/studio_android_npu.dart';
import '../../domain/studio_model_descriptor.dart';
import '../../ports/model_storage_port.dart';
import '../../services/discovery/local_model_scanner.dart';
import 'local_npu_model_stub.dart'
    if (dart.library.io) 'local_npu_model_io.dart';
import 'model_partial_bytes_stub.dart'
    if (dart.library.io) 'model_partial_bytes_io.dart';

/// Default [StudioModelStoragePort] backed by `llamadart`'s
/// [DefaultModelDownloadManager], [LocalModelScanner], and cooperative
/// [ModelDownloadCancelToken]s.
class DefaultStudioModelStorageAdapter
    implements StudioResumableModelStoragePort, StudioMediaTekModelStoragePort {
  /// Creates a [DefaultStudioModelStorageAdapter].
  DefaultStudioModelStorageAdapter({
    ModelDownloadManager? downloadManager,
    LocalModelScanner? localScanner,
    DateTime Function()? now,
    String? mediaTekModelDirectory,
  }) : _manager = downloadManager ?? DefaultModelDownloadManager.auto(),
       _scanner = localScanner ?? LocalModelScanner(),
       _now = now ?? DateTime.now,
       _mediaTekModel = mediaTekModelDirectory == null
           ? null
           : StudioAndroidNpu.mediaTekModel(
               '$mediaTekModelDirectory/${StudioAndroidNpu.mediaTekFilename}',
             );

  final ModelDownloadManager _manager;
  final LocalModelScanner _scanner;
  final DateTime Function() _now;
  final StudioModelDescriptor? _mediaTekModel;
  StudioModelDescriptor? _importedMediaTek;
  final Map<String, DateTime> _lastDownloadEvent = <String, DateTime>{};
  final Map<String, Future<ResolvedModelAssets> Function()> _interrupted =
      <String, Future<ResolvedModelAssets> Function()>{};

  static const _progressInterval = Duration(milliseconds: 100);
  static final _permanentFailure = RegExp(
    r"^Checksum mismatch for |^Failed to download .*: (?:the server's TLS "
    r'certificate|the TLS handshake)',
  );
  static final _socketInterruption = RegExp(
    r'^(?:HttpException: )*SocketException: (?:Failed host lookup: |'
    r'Connection (?:reset by peer|timed out|closed)\b|'
    r'Broken pipe\b|Software caused connection abort\b)',
  );
  static final _httpInterruption = RegExp(
    r'^(?:HttpException: )+(?:Connection closed (?:while receiving data|'
    r'before (?:full header|full body|response|data) was received)|'
    r'Timed out waiting for download (?:response headers|data))\b',
  );
  final Map<String, ModelDownloadCancelToken> _activeTokens =
      <String, ModelDownloadCancelToken>{};
  final StreamController<StudioModelDownloadProgress> _progressController =
      StreamController<StudioModelDownloadProgress>.broadcast();

  LocalModelScanResult _latestScan = const LocalModelScanResult();

  /// Underlying `llamadart` [ModelDownloadManager].
  ModelDownloadManager get downloadManager => _manager;

  /// Underlying [LocalModelScanner].
  LocalModelScanner get localScanner => _scanner;

  @override
  Stream<StudioModelDownloadProgress> get progressStream =>
      _progressController.stream;

  @override
  List<StudioModelDescriptor> get discoveredLocalModels =>
      <StudioModelDescriptor>[
        ..._latestScan.standaloneModels.where(
          (model) => !StudioAndroidNpu.isMediaTekFilename(model.filename),
        ),
        ?_importedMediaTek,
      ];

  @override
  int get discoveredLocalBytes => _latestScan.totalUniqueBytes;

  @override
  Future<List<StudioModelDescriptor>> refreshLocalModels({
    List<String> extraDirectories = const <String>[],
  }) async {
    _latestScan = await _scanner.scan(extraDirectories: extraDirectories);
    final mediaTek = _mediaTekModel;
    _importedMediaTek =
        mediaTek != null && await localNpuModelExists(mediaTek.sourceUri)
        ? mediaTek
        : null;
    return discoveredLocalModels;
  }

  @override
  Future<StudioModelDescriptor> importMediaTekModel(String localPath) async {
    final mediaTek = _mediaTekModel;
    final source = ModelSource.parse(localPath).path;
    if (mediaTek == null || source == null) {
      throw LlamaUnsupportedException(
        'Import the MediaTek MT6989 model from a local Android file.',
      );
    }
    await stageLocalNpuModel(source, mediaTek.sourceUri, mediaTek.sizeBytes, (
      path,
    ) async {
      await _verifyMediaTekModel(path);
    });
    _importedMediaTek = mediaTek;
    return mediaTek;
  }

  Future<ModelCacheEntry> _verifyMediaTekModel(String path) async {
    try {
      final verified = await _manager.ensureModel(
        ModelSource.path(path, format: ModelFormat.liteRtLm),
        options: ModelLoadOptions(sha256: StudioAndroidNpu.mediaTekModelSha256),
      );
      if (verified.bytes == StudioAndroidNpu.mediaTekModelBytes &&
          verified.sha256 == StudioAndroidNpu.mediaTekModelSha256) {
        return verified;
      }
    } on LlamaException {
      // The public error does not expose the selected local path.
    }
    throw LlamaUnsupportedException(
      'The local MediaTek MT6989 model must match the publisher size and SHA-256.',
    );
  }

  @override
  Future<List<ModelCacheEntry>> listCachedEntries() async {
    try {
      return await _manager.list();
    } on LlamaUnsupportedException {
      return const <ModelCacheEntry>[];
    }
  }

  @override
  Future<bool> isCached(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
  }) async {
    if (isWeb) {
      return false;
    }
    if (StudioAndroidNpu.isMediaTekModel(descriptor)) {
      final mediaTek = _mediaTekModel;
      return mediaTek != null &&
          descriptor.sourceUri == mediaTek.sourceUri &&
          await localNpuModelExists(mediaTek.sourceUri);
    }
    final primary = descriptor.primarySource(isWeb: false);
    if (_latestScan.curatedAssetsById.containsKey(descriptor.id)) {
      return true;
    }
    try {
      if (primary.isRemote) {
        final primaryEntry = await _manager.get(primary.cacheKey);
        if (primaryEntry == null) {
          return false;
        }
      }
      for (final companion in descriptor.companions) {
        final compSource = companion.toModelSource(isWeb: false);
        if (compSource.isRemote) {
          final compEntry = await _manager.get(compSource.cacheKey);
          if (compEntry == null) {
            return false;
          }
        }
      }
      return true;
    } on LlamaUnsupportedException {
      return false;
    }
  }

  @override
  Future<ResolvedModelAssets> ensureDownloaded(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
    String? bearerToken,
    bool userInitiated = false,
  }) async {
    _interrupted.remove(descriptor.id);
    if (StudioAndroidNpu.isMediaTekModel(descriptor)) {
      final mediaTek = _mediaTekModel;
      if (isWeb ||
          mediaTek == null ||
          descriptor.sourceUri != mediaTek.sourceUri) {
        throw LlamaUnsupportedException(
          'Import the MediaTek MT6989 model into Studio from a local file.',
        );
      }
      final verified = await _verifyMediaTekModel(mediaTek.sourceUri);
      return ResolvedModelAssets(
        descriptor: mediaTek,
        primarySource: ModelSource.path(
          mediaTek.sourceUri,
          format: ModelFormat.liteRtLm,
        ),
        verifiedPrimarySha256: verified.sha256,
      );
    }
    final primary = descriptor.primarySource(isWeb: isWeb);
    final tensorModel = StudioAndroidNpu.isTensorModel(descriptor);
    if (isWeb) {
      // On WebGPU, engines stream remote URLs directly via browser Fetch/Cache.
      final webCompanions = <String, ModelSource>{
        for (final companion in descriptor.companions)
          companion.role: companion.toModelSource(isWeb: true),
      };
      // Runtime Fetch owns transfer progress; resolving URLs does not mean
      // the browser has downloaded or initialized the model.
      return ResolvedModelAssets(
        descriptor: descriptor,
        primarySource: primary,
        companionSources: webCompanions,
      );
    }

    // Pure local assets need no download task. Mixed sources share the same
    // progress and cancellation path as fully remote models below.
    if (primary.isLocal &&
        descriptor.companions.every(
          (StudioModelCompanionAsset asset) =>
              asset.toModelSource(isWeb: false).isLocal,
        )) {
      final localCompanions = <String, ModelSource>{
        for (final companion in descriptor.companions)
          companion.role: companion.toModelSource(isWeb: false),
      };
      _emit(
        StudioModelDownloadProgress(
          modelId: descriptor.id,
          stage: ModelDownloadTaskStage.ready,
          fraction: 1.0,
          statusLabel: 'Loaded from local path',
        ),
      );
      return ResolvedModelAssets(
        descriptor: descriptor,
        primarySource: primary,
        companionSources: localCompanions,
      );
    }

    // Zero-copy fast path 2: Curated model already matched on local disk.
    final scannedCurated = _latestScan.curatedAssetsById[descriptor.id];
    if (scannedCurated != null &&
        (!tensorModel || await _manager.get(primary.cacheKey) == null)) {
      var resolved = scannedCurated;
      if (tensorModel) {
        final pinned = CuratedModelCatalog.tensorG6Gemma;
        try {
          final verified = await _manager.ensureModel(
            scannedCurated.primarySource,
            options: ModelLoadOptions(sha256: pinned.sha256),
          );
          if (verified.bytes != pinned.sizeBytes ||
              verified.sha256 != pinned.sha256) {
            throw LlamaModelException('Tensor G6 model verification failed.');
          }
          resolved = ResolvedModelAssets(
            descriptor: descriptor,
            primarySource: scannedCurated.primarySource,
            verifiedPrimarySha256: verified.sha256,
          );
        } on LlamaModelException {
          throw LlamaUnsupportedException(
            'The local Tensor G6 model does not match the pinned Gemma bundle. '
            'Remove it from the scanned folder and download the verified model.',
          );
        }
      }
      _emit(
        StudioModelDownloadProgress(
          modelId: descriptor.id,
          stage: ModelDownloadTaskStage.ready,
          fraction: 1.0,
          statusLabel: 'Cached locally',
        ),
      );
      return resolved;
    }

    _activeTokens[descriptor.id]?.cancel();
    final cancelToken = ModelDownloadCancelToken();
    _activeTokens[descriptor.id] = cancelToken;

    final totalExpected = descriptor.effectiveSizeBytes(isWeb: false);
    var completedBytes = 0;
    var currentSource = primary;

    Future<ModelCacheEntry> ensureFile(
      ModelSource source,
      String filename,
      String? sha256,
    ) async {
      currentSource = source;
      var reportedEnd = false;
      final entry = await _manager.ensureModel(
        source,
        options: ModelLoadOptions(
          sha256: sha256,
          cachePolicy: tensorModel && !userInitiated
              ? ModelCachePolicy.cacheOnly
              : ModelCachePolicy.preferCached,
          bearerToken: bearerToken,
          cancelToken: cancelToken,
        ),
        onProgress: (ModelDownloadProgress progress) {
          if (cancelToken.isCancelled) return;
          final fileTotal = progress.totalBytes;
          final fileComplete =
              fileTotal != null &&
              fileTotal > 0 &&
              progress.receivedBytes == fileTotal;
          if (fileComplete && reportedEnd) return;
          reportedEnd = fileComplete;
          final verifying = fileComplete && sha256 != null;
          final received = completedBytes + progress.receivedBytes;
          final total = totalExpected > 0
              ? totalExpected
              : completedBytes + (fileTotal ?? 0);
          _emit(
            StudioModelDownloadProgress(
              modelId: descriptor.id,
              stage: verifying
                  ? ModelDownloadTaskStage.verifying
                  : ModelDownloadTaskStage.downloading,
              userInitiated: userInitiated,
              receivedBytes: received,
              totalBytes: total,
              fraction: total > 0
                  ? (received / total).clamp(0.0, 1.0)
                  : progress.fraction,
              statusLabel: verifying
                  ? 'Verifying SHA-256 for $filename...'
                  : 'Downloading $filename...',
            ),
            finalBytes: fileComplete,
          );
        },
      );
      if (cancelToken.isCancelled) {
        throw LlamaStateException('Model download cancelled.');
      }
      completedBytes += entry.bytes ?? 0;
      return entry;
    }

    try {
      _emit(
        StudioModelDownloadProgress(
          modelId: descriptor.id,
          stage: ModelDownloadTaskStage.checkingCache,
          userInitiated: userInitiated,
          totalBytes: totalExpected,
          statusLabel: 'Checking cache for ${descriptor.filename}...',
        ),
      );

      final primaryEntry = await ensureFile(
        primary,
        descriptor.filename,
        descriptor.sha256,
      );
      if (tensorModel &&
          primaryEntry.bytes != CuratedModelCatalog.tensorG6Gemma.sizeBytes) {
        throw LlamaUnsupportedException(
          'The Tensor G6 model must match the pinned bundle size.',
        );
      }

      final resolvedCompanions = <String, ModelSource>{};
      for (final companion in descriptor.companions) {
        final compEntry = await ensureFile(
          companion.toModelSource(isWeb: false),
          companion.filename,
          companion.sha256,
        );
        resolvedCompanions[companion.role] = ModelSource.path(
          compEntry.filePath,
        );
      }

      _emit(
        StudioModelDownloadProgress(
          modelId: descriptor.id,
          stage: ModelDownloadTaskStage.ready,
          userInitiated: userInitiated,
          receivedBytes: completedBytes,
          totalBytes: completedBytes,
          fraction: 1.0,
          statusLabel: 'Cached locally',
        ),
      );

      return ResolvedModelAssets(
        descriptor: descriptor,
        verifiedPrimarySha256: primaryEntry.sha256,
        primarySource: ModelSource.path(
          primaryEntry.filePath,
          format: descriptor.format,
        ),
        companionSources: resolvedCompanions,
      );
    } catch (error) {
      if (!cancelToken.isCancelled) {
        final interrupted =
            currentSource.isRemote && _isTransportInterruption(error);
        final partialBytes = interrupted
            ? await readModelPartialBytes(_manager, currentSource)
            : 0;
        if (!cancelToken.isCancelled) {
          if (interrupted) {
            _interrupted[descriptor.id] = () => ensureDownloaded(
              descriptor,
              isWeb: isWeb,
              bearerToken: bearerToken,
              userInitiated: userInitiated,
            );
          }
          _emit(
            StudioModelDownloadProgress(
              modelId: descriptor.id,
              stage: ModelDownloadTaskStage.failed,
              receivedBytes: completedBytes + partialBytes,
              errorMessage: error.toString(),
              interrupted: interrupted,
              userInitiated: userInitiated,
            ),
          );
        }
      }
      rethrow;
    } finally {
      if (identical(_activeTokens[descriptor.id], cancelToken)) {
        _activeTokens.remove(descriptor.id);
      }
    }
  }

  @override
  Future<ResolvedModelAssets?> resumeInterruptedDownload(
    String modelId,
  ) async => _interrupted.remove(modelId)?.call();

  @override
  void cancelDownload(String modelId) {
    _interrupted.remove(modelId);
    _activeTokens.remove(modelId)?.cancel();
    _emit(
      StudioModelDownloadProgress(
        modelId: modelId,
        stage: ModelDownloadTaskStage.cancelled,
        statusLabel: 'Download cancelled',
      ),
    );
  }

  @override
  Future<void> removeCachedModel(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
  }) async {
    _interrupted.remove(descriptor.id);
    if (isWeb) {
      return;
    }
    if (StudioAndroidNpu.isMediaTekModel(descriptor)) {
      final mediaTek = _mediaTekModel;
      if (mediaTek != null && descriptor.sourceUri == mediaTek.sourceUri) {
        await removeLocalNpuModel(mediaTek.sourceUri);
        _importedMediaTek = null;
      }
      return;
    }
    final primary = descriptor.primarySource(isWeb: false);
    if (primary.isRemote) {
      await _manager.remove(primary.cacheKey);
    }
    for (final companion in descriptor.companions) {
      final compSource = companion.toModelSource(isWeb: false);
      if (compSource.isRemote) {
        await _manager.remove(compSource.cacheKey);
      }
    }
    _emit(
      StudioModelDownloadProgress(
        modelId: descriptor.id,
        stage: ModelDownloadTaskStage.idle,
      ),
    );
  }

  @override
  Future<void> removeCacheEntry(String cacheKey) async {
    await _manager.remove(cacheKey);
  }

  @override
  Future<List<ModelCacheEntry>> pruneCache({
    Duration? maxAge,
    int? maxBytes,
  }) async {
    try {
      return await _manager.prune(maxAge: maxAge, maxBytes: maxBytes);
    } on LlamaUnsupportedException {
      return const <ModelCacheEntry>[];
    }
  }

  @override
  Future<void> dispose() async {
    for (final token in _activeTokens.values) {
      token.cancel();
    }
    _activeTokens.clear();
    _interrupted.clear();
    _lastDownloadEvent.clear();
    await _progressController.close();
  }

  static bool _isTransportInterruption(Object error) {
    if (error is! LlamaModelException ||
        _permanentFailure.hasMatch(error.message)) {
      return false;
    }
    // The IO manager wraps exhausted IO retries in redacted exception text.
    final Object? details = error.details;
    return details is String &&
        (_socketInterruption.hasMatch(details) ||
            _httpInterruption.hasMatch(details));
  }

  void _emit(StudioModelDownloadProgress progress, {bool finalBytes = false}) {
    if (_progressController.isClosed) return;
    if (progress.stage == ModelDownloadTaskStage.downloading) {
      final now = _now();
      final last = _lastDownloadEvent[progress.modelId];
      if (!finalBytes && last != null) {
        final elapsed = now.difference(last);
        if (!elapsed.isNegative && elapsed < _progressInterval) return;
      }
      _lastDownloadEvent[progress.modelId] = now;
    } else {
      _lastDownloadEvent.remove(progress.modelId);
    }
    _progressController.add(progress);
  }
}
