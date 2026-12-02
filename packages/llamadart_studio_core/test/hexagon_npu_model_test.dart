import 'dart:io';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

const _assetsDir = '/app/hexagon';
const _hexagon = StudioHexagonNpu.available(_assetsDir, deviceName: 'HTP0');
const _hexagonHost = StudioAndroidNpu.hexagon(_hexagon);
const _tensorHost = StudioAndroidNpu.available('/app/dispatch');
const _mediaTekHost = StudioAndroidNpu.available(
  '/app/dispatch',
  vendor: LiteRtLmNpuVendor.mediaTek,
);
const _unsupportedHost = StudioAndroidNpu.unavailable();
const _qwen = CuratedModelCatalog.hexagonQwen3;
const _tensor = CuratedModelCatalog.tensorG6Gemma;
const _npu = StudioSettings(computeDevice: ComputeDevice.npu);
const _liteRt = StudioModelDescriptor(
  id: 'ordinary-litert',
  name: 'Ordinary LiteRT-LM',
  description: '',
  category: StudioModelCategory.chat,
  filename: 'ordinary.litertlm',
  sourceUri: '/models/ordinary.litertlm',
);

void main() {
  test('catalog pins the qualified Qwen3 artifact for native hosts', () {
    expect(_qwen.id, 'qwen3-0.6b-q4-0');
    expect(_qwen.filename, 'Qwen3-0.6B-Q4_0.gguf');
    expect(
      _qwen.sourceUri,
      'https://huggingface.co/unsloth/Qwen3-0.6B-GGUF/resolve/'
      '50968a4468ef4233ed78cd7c3de230dd1d61a56b/Qwen3-0.6B-Q4_0.gguf?download=true',
    );
    expect(_qwen.sizeBytes, 382156480);
    expect(
      _qwen.sha256,
      '33bcc57074ec7b6eada5a90651ee546ec0c2b271002c22baf9f1b2dd1e8f75cb',
    );
    expect(_qwen.isRecommended, isFalse);
    expect(_qwen.availability, StudioModelAvailability.nativeOnly);
    final catalog = CuratedModelCatalog.models;
    expect(catalog[catalog.indexOf(_tensor) + 1], _qwen);
  });

  test('Hexagon and LiteRT-LM eligibility are scoped to the model format', () {
    expect(_hexagonHost.hexagon.isAvailable, isTrue);
    expect(const StudioHexagonNpu.available('').isAvailable, isFalse);
    expect(const StudioHexagonNpu.unavailable().isAvailable, isFalse);
    expect(_hexagonHost.reasonForModel(null), contains('Select a GGUF'));
    expect(_unsupportedHost.reasonForModel(null), contains('LiteRT-LM'));
    expect(_hexagonHost.reasonForModel(_qwen), isNull);
    expect(_hexagonHost.reasonForModel(_tensor), contains('LiteRT-LM'));
    expect(_tensorHost.reasonForModel(_qwen), contains('Tensor G6'));
    expect(
      _hexagonHost.modelParams(descriptor: _qwen, settings: _npu, isWeb: false),
      isNull,
    );
    expect(
      _hexagonHost.hexagonModelParams(
        descriptor: _liteRt,
        settings: _npu,
        isWeb: false,
      ),
      isNull,
    );
    expect(
      _hexagonHost.hexagonModelParams(
        descriptor: _qwen,
        settings: const StudioSettings(),
        isWeb: false,
      ),
      isNull,
    );
    const combined = StudioAndroidNpu.available(
      '/app/dispatch',
      hexagon: _hexagon,
    );
    expect(combined.reasonForModel(_qwen), isNull);
    expect(combined.reasonForModel(_tensor), isNull);
  });

  test('LiteRT-LM still requires the verified vendor bundle and digest', () {
    final mediaTek = StudioAndroidNpu.mediaTekModel(
      '/models/mediatek.litertlm',
    );
    for (final (host, model) in [
      (_tensorHost, _tensor),
      (_mediaTekHost, mediaTek),
    ]) {
      expect(
        () => host.modelParams(descriptor: model, settings: _npu, isWeb: false),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(
        host
            .modelParams(
              descriptor: model,
              settings: _npu,
              isWeb: false,
              verifiedPrimarySha256: model.sha256,
            )
            ?.device,
        ComputeDevice.npu,
      );
    }
    expect(
      () => _tensorHost.modelParams(
        descriptor: mediaTek,
        settings: _npu,
        isWeb: false,
        verifiedPrimarySha256: mediaTek.sha256,
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  test('Hexagon parameters normalize backend, offload and MoE cache', () {
    final params = _hexagonHost.hexagonModelParams(
      descriptor: _qwen,
      settings: _npu.copyWith(
        preferredBackend: GpuBackend.cpu,
        gpuLayers: 0,
        cpuMoeLayers: 2,
        moeCacheBytes: 256,
      ),
      isWeb: false,
    )!;
    expect(params.validate, returnsNormally);
    expect(params.hexagonAssetsDir, _assetsDir);
    expect(params.device, ComputeDevice.npu);
    expect(params.preferredBackend, GpuBackend.auto);
    expect(params.gpuLayers, ModelParams.maxGpuLayers);
    expect(params.moeCacheBytes, 0);
    expect(
      _hexagonHost
          .hexagonModelParams(
            descriptor: _qwen,
            settings: _npu.copyWith(gpuLayers: 7),
            isWeb: false,
          )
          ?.gpuLayers,
      7,
    );
  });

  test('explicit GGUF NPU fails on non-Hexagon hosts and Web', () {
    for (final (host, isWeb, reason) in [
      (_unsupportedHost, false, 'Hexagon HTP'),
      (_tensorHost, false, 'Tensor G6'),
      (_mediaTekHost, false, 'MediaTek MT6989'),
      (_hexagonHost, true, 'Android arm64'),
    ]) {
      expect(
        () => host.hexagonModelParams(
          descriptor: _qwen,
          settings: _npu,
          isWeb: isWeb,
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains(reason),
          ),
        ),
      );
    }
  });

  group('Direct inference', () {
    late _RecordingBackend backend;
    late StudioModelDescriptor descriptor;
    late ResolvedModelAssets assets;

    setUp(() async {
      final scratch = await Directory.systemTemp.createTemp(
        'studio-npu-pr1-port-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final model = await File(
        '${scratch.path}/model.gguf',
      ).writeAsString('GGUF');
      descriptor = StudioModelDescriptor(
        id: 'custom:${model.path}',
        name: 'Local GGUF',
        description: '',
        category: StudioModelCategory.chat,
        filename: 'model.gguf',
        sourceUri: model.path,
      );
      assets = ResolvedModelAssets(
        descriptor: descriptor,
        primarySource: ModelSource.path(model.path),
      );
      backend = _RecordingBackend();
    });

    for (final useCustomSource in [false, true]) {
      final entryPoint = useCustomSource ? 'loadCustomSource' : 'loadModel';

      Future<void> load(DirectLlamaInferencePort port) => useCustomSource
          ? port.loadCustomSource(
              descriptor: descriptor,
              settings: _npu,
              isWeb: false,
            )
          : port.loadModel(assets: assets, settings: _npu, isWeb: false);

      test(
        '$entryPoint routes GGUF NPU and preserves llama.cpp capabilities',
        () async {
          final port = DirectLlamaInferencePort(
            backend: backend,
            androidNpu: _hexagonHost,
          );
          addTearDown(port.dispose);

          await load(port);

          expect(backend.loadParams?.device, ComputeDevice.npu);
          expect(backend.loadParams?.hexagonAssetsDir, _assetsDir);
          final capabilities = port.runtimeStore.state.capabilities!;
          expect(capabilities.runtime, LlamaRuntime.llamaCpp);
          expect(capabilities.supportsToolCalling, isTrue);
          expect(capabilities.supportsStructuredOutput, isTrue);
          expect(capabilities.supportsGrammar, isTrue);
        },
      );

      test('$entryPoint refuses unavailable GGUF NPU before loading', () async {
        final port = DirectLlamaInferencePort(backend: backend);
        addTearDown(port.dispose);

        await expectLater(
          load(port),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(backend.loadParams, isNull);
      });
    }
  });

  group('Model Hub', () {
    late StudioShellController shell;
    late _RecordingInference inference;
    late FakeStudioStoragePort storage;

    setUp(() async {
      shell = StudioShellController(keyValueStore: InMemoryKeyValueStore());
      inference = _RecordingInference();
      storage = FakeStudioStoragePort();
      addTearDown(shell.dispose);
      addTearDown(inference.dispose);
      addTearDown(storage.dispose);
      await shell.initialize();
    });

    ModelHubController hubFor(StudioAndroidNpu host, {bool isWeb = false}) {
      final hub = ModelHubController(
        deps: StudioStorageAndInferenceDeps(
          storagePort: storage,
          inferencePort: inference,
          shellController: shell,
        ),
        isWeb: isWeb,
        isMobile: !isWeb,
        androidNpu: host,
      );
      addTearDown(hub.dispose);
      return hub;
    }

    test('recommends each NPU model on its matching native host', () {
      for (final (host, model, badge) in [
        (_hexagonHost, _qwen, 'Recommended · Hexagon NPU'),
        (_tensorHost, _tensor, 'Recommended · Tensor G6 NPU'),
      ]) {
        final hub = hubFor(host);
        expect(hub.isRecommendedForHost(model), isTrue);
        expect(hub.hostRecommendationBadge(model), badge);
        for (final mismatch in [
          hubFor(_unsupportedHost),
          hubFor(host, isWeb: true),
        ]) {
          expect(mismatch.isRecommendedForHost(model), isFalse);
          expect(mismatch.hostRecommendationBadge(model), isNull);
        }
      }
      expect(
        hubFor(
          _unsupportedHost,
        ).isRecommendedForHost(CuratedModelCatalog.models.first),
        isTrue,
      );
    });

    test(
      'Hexagon defaults to NPU and reload preserves CPU, GPU and Auto',
      () async {
        final hub = hubFor(_hexagonHost);
        await shell.updateSettings(
          (settings) => settings.copyWith(
            gpuLayers: 0,
            preferredBackend: GpuBackend.cpu,
            moeCacheBytes: 256,
          ),
        );

        await hub.activateChatModel(_qwen, userInitiated: true);

        expect(inference.settings?.computeDevice, ComputeDevice.npu);
        expect(inference.settings?.preferredBackend, GpuBackend.auto);
        expect(inference.settings?.gpuLayers, 99);
        expect(inference.settings?.moeCacheBytes, 0);

        for (final device in [
          ComputeDevice.cpu,
          ComputeDevice.gpu,
          ComputeDevice.auto,
        ]) {
          await shell.updateSettings(
            (settings) => settings.copyWith(computeDevice: device),
          );
          await hub.reloadActiveModel();
          expect(inference.settings?.computeDevice, device);
        }
      },
    );

    test(
      'explicit switch keeps Hexagon for GGUF and resets for LiteRT-LM',
      () async {
        final hub = hubFor(_hexagonHost);
        await hub.activateChatModel(_qwen, userInitiated: true);
        await hub.activateChatModel(
          CuratedModelCatalog.models.first,
          userInitiated: true,
        );
        expect(inference.settings?.computeDevice, ComputeDevice.npu);

        await hub.activateChatModel(_liteRt, userInitiated: true);
        expect(inference.settings?.computeDevice, ComputeDevice.auto);

        await hub.activateChatModel(_qwen, userInitiated: true);
        await hub.loadCustomModel(pathOrUrl: '/models/ordinary.litertlm');
        expect(inference.settings?.computeDevice, ComputeDevice.auto);
      },
    );

    test('cached Hexagon NPU startup refuses an unavailable host', () async {
      final hub = hubFor(_unsupportedHost);
      await shell.updateSettings(
        (settings) => settings.copyWith(
          activeModelId: _qwen.id,
          autoLoadLastModel: true,
          computeDevice: ComputeDevice.npu,
        ),
      );

      await hub.initialize();

      expect(hub.state.activationErrorMessage, contains('Hexagon HTP'));
      expect(inference.settings, isNull);
    });

    test('curated reload passes through an unavailable explicit NPU', () async {
      final hub = hubFor(_unsupportedHost);
      await hub.activateChatModel(_qwen, userInitiated: true);
      expect(inference.settings?.computeDevice, ComputeDevice.auto);
      inference.androidNpu = _unsupportedHost;
      await shell.updateSettings(
        (settings) => settings.copyWith(computeDevice: ComputeDevice.npu),
      );

      await expectLater(
        hub.reloadActiveModel(),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(inference.settings?.computeDevice, ComputeDevice.npu);
      expect(shell.currentSettings.computeDevice, ComputeDevice.npu);
    });

    test('custom reload and retry keep an unavailable explicit NPU', () async {
      final hub = hubFor(_unsupportedHost);
      await hub.loadCustomModel(pathOrUrl: '/models/local.gguf');
      inference.androidNpu = _unsupportedHost;
      await shell.updateSettings(
        (settings) => settings.copyWith(computeDevice: ComputeDevice.npu),
      );

      for (final load in [hub.reloadActiveModel, hub.retryLastChatModelLoad]) {
        await expectLater(load(), throwsA(isA<LlamaUnsupportedException>()));
        expect(inference.settings?.computeDevice, ComputeDevice.npu);
        expect(shell.currentSettings.computeDevice, ComputeDevice.npu);
      }
    });

    test(
      'fresh custom load resets stale NPU when the target is ineligible',
      () async {
        final hub = hubFor(_unsupportedHost);
        await hub.loadCustomModel(pathOrUrl: '/models/local.gguf');
        await shell.updateSettings(
          (settings) => settings.copyWith(computeDevice: ComputeDevice.npu),
        );

        await hub.loadCustomModel(pathOrUrl: '/models/other.gguf');

        expect(inference.settings?.computeDevice, ComputeDevice.auto);
        expect(shell.currentSettings.computeDevice, ComputeDevice.auto);
      },
    );
  });
}

class _RecordingBackend extends FakeSpeculativeFallbackBackend
    implements BackendRuntimeIdentity, BackendGrammarConstraintsSupport {
  ModelParams? loadParams;

  @override
  LlamaRuntime get runtime => LlamaRuntime.llamaCpp;

  @override
  bool get supportsGrammarConstraints => true;

  @override
  Future<int> modelLoad(String path, ModelParams params) {
    loadParams = params;
    return super.modelLoad(path, params);
  }
}

class _RecordingInference extends FakeInferencePort {
  final _runtime = StateStore<StudioRuntimeSnapshot>(
    const StudioRuntimeSnapshot(),
  );
  StudioSettings? settings;
  StudioAndroidNpu? androidNpu;

  @override
  ReadOnlyStore<StudioRuntimeSnapshot> get runtimeStore => _runtime;

  @override
  Future<void> loadModel({
    required ResolvedModelAssets assets,
    required StudioSettings settings,
    required bool isWeb,
    int? autoTunedFromContextSize,
  }) => loadCustomSource(
    descriptor: assets.descriptor,
    settings: settings,
    isWeb: isWeb,
  );

  @override
  Future<void> loadCustomSource({
    required StudioModelDescriptor descriptor,
    required StudioSettings settings,
    required bool isWeb,
  }) async {
    this.settings = settings;
    androidNpu?.hexagonModelParams(
      descriptor: descriptor,
      settings: settings,
      isWeb: isWeb,
    );
    _runtime.set(
      StudioRuntimeSnapshot(
        phase: StudioEnginePhase.ready,
        activeDescriptor: descriptor,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    await _runtime.dispose();
    await super.dispose();
  }
}
