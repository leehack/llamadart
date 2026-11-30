import 'dart:async';
import 'dart:io';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

void main() {
  for (final failure in <String?>[null, 'preparation', 'runtime']) {
    test(
      'activation is visible through preparation and load ($failure)',
      () async {
        final storage = _DelayedStorage();
        final inference = _DelayedInference();
        final shell = StudioShellController(
          keyValueStore: InMemoryKeyValueStore(),
        );
        final hub = ModelHubController(
          deps: StudioStorageAndInferenceDeps(
            storagePort: storage,
            inferencePort: inference,
            shellController: shell,
          ),
          isWeb: false,
          isMobile: false,
        );
        addTearDown(() async {
          await hub.dispose();
          await shell.dispose();
          await inference.dispose();
          await storage.dispose();
        });
        final descriptor = CuratedModelCatalog.models.first;
        final operation = hub.activateChatModel(descriptor);
        final expected = failure == null
            ? expectLater(operation, completes)
            : expectLater(operation, throwsStateError);

        expect(hub.state.activatingDescriptor, same(descriptor));
        expect(inference.loadEntered.isCompleted, isFalse);
        if (failure == 'preparation') {
          storage.preparation.completeError(StateError('Preparation failed'));
        } else {
          storage.preparation.complete();
          await inference.loadEntered.future;
          expect(hub.state.activatingDescriptor, same(descriptor));
          if (failure == 'runtime') {
            inference.loadFinished.completeError(StateError('Load failed'));
          } else {
            inference.loadFinished.complete();
          }
        }
        await expected;
        expect(hub.state.activatingDescriptor, isNull);
      },
    );
  }
  test('custom activation stays visible and clears on load failure', () async {
    final storage = FakeStudioStoragePort();
    final inference = _DelayedInference();
    final shell = StudioShellController(keyValueStore: InMemoryKeyValueStore());
    final hub = ModelHubController(
      deps: StudioStorageAndInferenceDeps(
        storagePort: storage,
        inferencePort: inference,
        shellController: shell,
      ),
      isWeb: false,
      isMobile: false,
    );
    addTearDown(() async {
      await hub.dispose();
      await shell.dispose();
      await inference.dispose();
      await storage.dispose();
    });
    final operation = hub.loadCustomModel(pathOrUrl: '/models/custom.gguf');
    final expected = expectLater(operation, throwsStateError);
    expect(hub.state.activatingDescriptor?.filename, 'custom.gguf');
    await inference.loadEntered.future;
    expect(hub.state.activatingDescriptor?.filename, 'custom.gguf');
    inference.loadFinished.completeError(StateError('Load failed'));
    await expected;
    expect(hub.state.activatingDescriptor, isNull);
  });

  test(
    'curated activation and reload record only the current fit input',
    () async {
      final (hub, shell, backend, descriptor) = await _autoTuneFixture();
      await hub.activateChatModel(descriptor);
      expect(hub.runtimeStore.state.resolvedContextSize, 2048);
      expect(hub.runtimeStore.state.autoTunedFromContextSize, 8192);

      await shell.updateSettings(
        (s) => s.copyWith(requestedContextSize: 16384),
      );
      await hub.reloadActiveModel();
      expect(hub.runtimeStore.state.resolvedContextSize, 2048);
      expect(hub.runtimeStore.state.autoTunedFromContextSize, 8192);

      backend.vramBytes = 16 * 1024 * 1024 * 1024;
      await hub.initialize();
      final loadingSnapshots = <StudioRuntimeSnapshot>[];
      final subscription = hub.runtimeStore.stream
          .where((snapshot) => snapshot.phase == StudioEnginePhase.loading)
          .listen(loadingSnapshots.add);
      addTearDown(subscription.cancel);
      await hub.reloadActiveModel();
      expect(loadingSnapshots, isNotEmpty);
      expect(
        loadingSnapshots.map((snapshot) => snapshot.autoTunedFromContextSize),
        everyElement(isNull),
      );
      expect(hub.runtimeStore.state.resolvedContextSize, 8192);
      expect(hub.runtimeStore.state.autoTunedFromContextSize, isNull);
    },
  );

  test('custom load clears Auto-Tune provenance from a curated load', () async {
    final (hub, shell, _, descriptor) = await _autoTuneFixture();
    await hub.activateChatModel(descriptor);
    expect(hub.runtimeStore.state.autoTunedFromContextSize, 8192);
    expect(shell.currentSettings.contextSize, 2048);

    await hub.loadCustomModel(pathOrUrl: descriptor.sourceUri);
    expect(hub.runtimeStore.state.resolvedContextSize, 2048);
    expect(hub.runtimeStore.state.autoTunedFromContextSize, isNull);
  });

  test('activation with Auto-Tune off clears prior fit provenance', () async {
    final (hub, shell, _, descriptor) = await _autoTuneFixture();
    await hub.activateChatModel(descriptor);
    expect(hub.runtimeStore.state.autoTunedFromContextSize, 8192);

    await shell.updateSettings((s) => s.copyWith(autoTuneHardware: false));
    await hub.reloadActiveModel();
    expect(hub.runtimeStore.state.resolvedContextSize, 2048);
    expect(hub.runtimeStore.state.autoTunedFromContextSize, isNull);
  });
}

Future<
  (
    ModelHubController,
    StudioShellController,
    _FitBackend,
    StudioModelDescriptor,
  )
>
_autoTuneFixture() async {
  final directory = await Directory.systemTemp.createTemp('studio_fit_');
  addTearDown(() => directory.delete(recursive: true));
  final model = await File(
    '${directory.path}/model.gguf',
  ).writeAsString('GGUF');
  final descriptor = StudioModelDescriptor(
    id: 'fit-model',
    name: 'Fit model',
    description: 'Memory fit fixture',
    category: StudioModelCategory.chat,
    filename: 'model.gguf',
    sourceUri: model.path,
    sizeBytes: 2 * 1024 * 1024 * 1024,
    preset: const StudioModelTuningPreset(contextSize: 8192),
  );
  final storage = FakeStudioStoragePort();
  final backend = _FitBackend();
  final inference = DirectLlamaInferencePort(backend: backend);
  final shell = StudioShellController(keyValueStore: InMemoryKeyValueStore());
  final hub = ModelHubController(
    deps: StudioStorageAndInferenceDeps(
      storagePort: storage,
      inferencePort: inference,
      shellController: shell,
    ),
    isWeb: false,
    isMobile: false,
  );
  addTearDown(() async {
    await hub.dispose();
    await shell.dispose();
    await inference.dispose();
    await storage.dispose();
  });
  await shell.updateSettings((s) => s.copyWith(autoLoadLastModel: false));
  await hub.initialize();
  return (hub, shell, backend, descriptor);
}

class _FitBackend extends FakeSpeculativeFallbackBackend
    implements BackendRuntimeIdentity {
  int vramBytes = 512 * 1024 * 1024;
  int contextSize = 0;

  @override
  LlamaRuntime get runtime => LlamaRuntime.llamaCpp;

  @override
  Future<({int total, int free})> getVramInfo() async =>
      (total: vramBytes, free: vramBytes);

  @override
  Future<int> contextCreate(int modelHandle, ModelParams params) async {
    contextSize = params.contextSize;
    return super.contextCreate(modelHandle, params);
  }

  @override
  Future<int> getContextSize(int contextHandle) async => contextSize;
}

class _DelayedStorage extends FakeStudioStoragePort {
  final Completer<void> preparation = Completer<void>();

  @override
  Future<ResolvedModelAssets> ensureDownloaded(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
    String? bearerToken,
    bool userInitiated = false,
  }) async {
    await preparation.future;
    return super.ensureDownloaded(
      descriptor,
      isWeb: isWeb,
      bearerToken: bearerToken,
    );
  }
}

class _DelayedInference extends UnloadedThenReadyInferencePort {
  final Completer<void> loadEntered = Completer<void>();
  final Completer<void> loadFinished = Completer<void>();

  @override
  Future<void> loadModel({
    required ResolvedModelAssets assets,
    required StudioSettings settings,
    required bool isWeb,
    int? autoTunedFromContextSize,
    bool userInitiated = true,
  }) async {
    loadEntered.complete();
    await loadFinished.future;
    await super.loadModel(
      assets: assets,
      settings: settings,
      isWeb: isWeb,
      autoTunedFromContextSize: autoTunedFromContextSize,
    );
  }

  @override
  Future<void> loadCustomSource({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
    bool userInitiated = true,
  }) async {
    loadEntered.complete();
    await loadFinished.future;
  }
}
