import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

const _model = CuratedModelCatalog.tensorG6Gemma;
const _availableHost = StudioAndroidNpu.available('/app/lib/arm64');
const _unavailableReason = 'Missing dispatch library';
const _unavailableHost = StudioAndroidNpu.unavailable(_unavailableReason);

void main() {
  late Directory root;
  late _ModelDownloads downloads;
  late DefaultStudioModelStorageAdapter storage;
  late _RecordingInference inference;
  late StudioShellController shell;

  setUp(() async {
    final temporary = await Directory.systemTemp.createTemp('studio_g6_hub_');
    root = Directory(await temporary.resolveSymbolicLinks());
    addTearDown(() => root.delete(recursive: true));
    downloads = _ModelDownloads(root.path);
    storage = DefaultStudioModelStorageAdapter(
      downloadManager: downloads,
      localScanner: LocalModelScanner(defaultRoots: [root.path]),
    );
    addTearDown(storage.dispose);
    inference = _RecordingInference();
    addTearDown(inference.dispose);
    shell = StudioShellController(keyValueStore: InMemoryKeyValueStore());
    addTearDown(shell.dispose);
    await shell.initialize();
  });

  ModelHubController hubFor(StudioAndroidNpu host) {
    final hub = ModelHubController(
      deps: StudioStorageAndInferenceDeps(
        storagePort: storage,
        inferencePort: inference,
        shellController: shell,
      ),
      isWeb: false,
      isMobile: true,
      androidNpu: host,
    );
    addTearDown(hub.dispose);
    return hub;
  }

  test(
    'downloads and picker activation reject G6 on an unsupported host',
    () async {
      final hub = hubFor(_unavailableHost);
      final unsupported = throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          _unavailableReason,
        ),
      );

      await expectLater(hub.downloadModel(_model), unsupported);
      await expectLater(
        hub.activateChatModel(_model, userInitiated: true),
        unsupported,
      );
      expect(downloads.requests, isEmpty);
      expect(inference.modelSettings, isNull);
    },
  );

  test('explicit downloads allow G6 on a supported host', () async {
    final hub = hubFor(_availableHost);

    final assets = await hub.downloadModel(_model);

    expect(
      downloads.requests.single.options.cachePolicy,
      ModelCachePolicy.preferCached,
    );
    expect(downloads.remoteTransfers, 1);
    expect(assets.verifiedPrimarySha256, _model.sha256);
  });

  for (final cacheDisappears in [false, true]) {
    test(
      'G6 restore is cache-only when the cache ${cacheDisappears ? 'disappears' : 'is present'}',
      () async {
        final hub = hubFor(_availableHost);
        downloads.cached = true;
        downloads.evictBeforeEnsure = cacheDisappears;
        await shell.updateSettings(
          (s) => s.copyWith(autoLoadLastModel: true, activeModelId: _model.id),
        );

        final completed = hub.store.stream
            .skipWhile((state) => state.activatingDescriptor == null)
            .firstWhere((state) => state.activatingDescriptor == null);
        await hub.initialize();
        final state = await completed;

        expect(
          downloads.requests.single.options.cachePolicy,
          ModelCachePolicy.cacheOnly,
        );
        expect(downloads.remoteTransfers, 0);
        if (cacheDisappears) {
          expect(
            state.activationErrorMessage,
            contains('Cached model disappeared'),
          );
          expect(inference.modelSettings, isNull);
        } else {
          expect(state.activationErrorMessage, isNull);
          expect(inference.modelSettings?.computeDevice, ComputeDevice.npu);
        }
      },
    );
  }

  test('catalog activation resets the previously forced G6 NPU', () async {
    final hub = hubFor(_availableHost);
    final model = CuratedModelCatalog.models.singleWhere(
      (model) => model.id == 'functiongemma-270m-q4-k-m',
    );

    await hub.activateChatModel(_model, userInitiated: true);
    expect(inference.modelSettings?.computeDevice, ComputeDevice.npu);

    await hub.activateChatModel(model, userInitiated: true);
    expect(inference.modelSettings?.computeDevice, ComputeDevice.auto);
  });

  for (final source in [
    '/models/local.gguf',
    'https://example.com/local.gguf',
  ]) {
    test('custom load from $source resets the previously forced NPU', () async {
      final hub = hubFor(_availableHost);
      expect(shell.currentSettings.computeDevice, ComputeDevice.auto);

      await hub.activateChatModel(_model, userInitiated: true);
      expect(shell.currentSettings.computeDevice, ComputeDevice.npu);
      expect(inference.modelSettings?.computeDevice, ComputeDevice.npu);

      await hub.loadCustomModel(pathOrUrl: source);
      expect(inference.customDescriptor?.sourceUri, source);
      expect(inference.customSettings?.computeDevice, ComputeDevice.auto);
      expect(shell.currentSettings.computeDevice, ComputeDevice.auto);
    });
  }

  test('a custom load preserves an explicit GPU choice', () async {
    final hub = hubFor(_availableHost);
    await shell.updateSettings(
      (s) => s.copyWith(
        activeModelId: _model.id,
        computeDevice: ComputeDevice.gpu,
      ),
    );

    await hub.loadCustomModel(pathOrUrl: '/models/local.gguf');

    expect(inference.customSettings?.computeDevice, ComputeDevice.gpu);
    expect(shell.currentSettings.computeDevice, ComputeDevice.gpu);
  });

  test(
    'a non-catalog model with the G6 filename is refused before download',
    () async {
      final hub = hubFor(_availableHost);
      const unpinned = StudioModelDescriptor(
        id: 'unverified-repo/bundle',
        name: 'Unverified Gemma',
        description: 'Test fixture',
        category: StudioModelCategory.chat,
        filename: 'gemma-4-E2B-it_Google_Tensor_G6.litertlm',
        sourceUri:
            'https://example.com/gemma-4-E2B-it_Google_Tensor_G6.litertlm',
      );

      await expectLater(
        hub.downloadModel(unpinned),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('pinned Tensor G6 bundle'),
          ),
        ),
      );
      expect(downloads.requests, isEmpty);
    },
  );

  for (final (description, sha256, bytes) in [
    ('matches the catalog', _model.sha256, _model.sizeBytes),
    ('has a wrong digest', List.filled(64, '0').join(), _model.sizeBytes),
    ('has a wrong byte count', _model.sha256, _model.sizeBytes - 1),
  ]) {
    test('scanned G6 bundle $description', () async {
      final file = File(p.join(root.path, _model.filename));
      final handle = await file.open(mode: FileMode.write);
      try {
        await handle.truncate(_model.sizeBytes);
      } finally {
        await handle.close();
      }
      downloads.localSha256 = sha256;
      downloads.localBytes = bytes;
      await storage.refreshLocalModels();
      expect(await storage.isCached(_model, isWeb: false), isTrue);

      final resolution = storage.ensureDownloaded(_model, isWeb: false);
      if (sha256 == _model.sha256 && bytes == _model.sizeBytes) {
        final assets = await resolution;
        expect(assets.primarySource.path, file.path);
        expect(assets.verifiedPrimarySha256, _model.sha256);
      } else {
        await expectLater(
          resolution,
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('local Tensor G6 model does not match'),
            ),
          ),
        );
      }
      final request = downloads.requests.single;
      expect(request.source.path, file.path);
      expect(request.options.sha256, _model.sha256);
      expect(downloads.remoteTransfers, 0);
    });
  }

  test('downloaded G6 bundle must have the catalog byte count', () async {
    downloads.remoteBytes = _model.sizeBytes - 1;
    final hub = hubFor(_availableHost);
    await expectLater(
      hub.downloadModel(_model),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          contains('pinned bundle size'),
        ),
      ),
    );
  });
}

class _ModelDownloads extends ThrowingModelDownloadManager {
  _ModelDownloads(this.cacheDirectory);

  final String cacheDirectory;
  final requests = <({ModelSource source, ModelLoadOptions options})>[];
  int remoteTransfers = 0;
  bool cached = false;
  bool evictBeforeEnsure = false;
  String? localSha256;
  int? localBytes;
  int remoteBytes = _model.sizeBytes;

  @override
  Future<ModelCacheEntry?> get(
    String cacheKey, {
    String? cacheDirectory,
  }) async {
    final source = _model.primarySource(isWeb: false);
    return cached && cacheKey == source.cacheKey ? _entry(source) : null;
  }

  @override
  Future<ModelCacheEntry> ensureModel(
    ModelSource source, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    requests.add((source: source, options: options));
    if (source.isRemote) {
      if (evictBeforeEnsure) cached = false;
      if (!cached) {
        if (options.cachePolicy == ModelCachePolicy.cacheOnly) {
          throw LlamaModelException('Cached model disappeared');
        }
        remoteTransfers++;
        cached = true;
      }
    }
    return _entry(source);
  }

  ModelCacheEntry _entry(ModelSource source) => ModelCacheEntry(
    sourceCanonicalKey: source.canonicalKey,
    cacheKey: source.cacheKey,
    fileName: source.fileName,
    filePath: source.path ?? p.join(cacheDirectory, source.fileName),
    bytes: source.isLocal ? localBytes : remoteBytes,
    sha256: source.isLocal ? localSha256 : _model.sha256,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}

class _RecordingInference extends FakeInferencePort {
  StudioSettings? modelSettings;
  StudioSettings? customSettings;
  StudioModelDescriptor? customDescriptor;

  @override
  Future<void> loadModel({
    required ResolvedModelAssets assets,
    required StudioSettings settings,
    required bool isWeb,
    int? autoTunedFromContextSize,
  }) async {
    modelSettings = settings;
  }

  @override
  Future<void> loadCustomSource({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
  }) async {
    customSettings = settings;
    customDescriptor = descriptor;
  }
}
