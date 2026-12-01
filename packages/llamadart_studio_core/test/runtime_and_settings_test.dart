import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

const int _mib = 1024 * 1024;
const int _gib = 1024 * _mib;

class _LlamaCppSpeculativeBackend extends FakeSpeculativeFallbackBackend
    implements BackendRuntimeIdentity {
  @override
  LlamaRuntime get runtime => LlamaRuntime.llamaCpp;
}

void main() {
  group('Qwen3.5 0.8B catalog pin', () {
    const source =
        'https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/'
        '6ab461498e2023f6e3c1baea90a8f0fe38ab64d0';
    final model = CuratedModelCatalog.byId('qwen3.5-0.8b-q4-k-m')!;

    test('pins weights and records the combined download size', () {
      const url = '$source/Qwen3.5-0.8B-Q4_K_M.gguf?download=true';
      expect(model.sourceUri, url);
      expect(model.webSourceUri ?? model.sourceUri, url);
      expect(model.sizeBytes, 532517120 + 204987232);
      expect(
        model.sha256,
        'bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517',
      );
    });

    test('pins the matching projector and records its size', () {
      const url = '$source/mmproj-F16.gguf?download=true';
      final projector = model.projectorCompanion!;
      expect(projector.sourceUri, url);
      expect(projector.webSourceUri ?? projector.sourceUri, url);
      expect(projector.sizeBytes, 204987232);
      expect(
        projector.sha256,
        '56e4c6cfe73b0c82e3e82bc518d7591997e61d81f723fc41a586f4fa69ea2453',
      );
    });
  });

  group('StateStore', () {
    test('deduplicates equal states and emits sliced updates', () async {
      final store = StateStore<int>(1);
      final emitted = <bool>[];
      final sub = store.select((int s) => s.isEven).listen(emitted.add);

      store.set(1);
      store.set(3);
      store.set(4);
      store.set(6);
      store.set(7);
      await Future<void>.delayed(Duration.zero);

      expect(emitted, <bool>[false, true, false]);
      await sub.cancel();
      await store.dispose();
    });
  });

  group('StudioConversation branching & codec', () {
    test('supports non-destructive sibling branches and round-trip JSON', () {
      final root = StudioConversation.create(id: 'c1', title: 'Test');
      final u1 = StudioMessage(
        id: 'u1',
        role: StudioRole.user,
        text: 'Hello',
        createdAt: DateTime.utc(2026, 1, 1),
      );
      final a1 = StudioMessage(
        id: 'a1',
        role: StudioRole.assistant,
        text: 'First reply',
        createdAt: DateTime.utc(2026, 1, 1, 0, 1),
      );
      final a2 = StudioMessage(
        id: 'a2',
        role: StudioRole.assistant,
        text: 'Regenerated reply',
        createdAt: DateTime.utc(2026, 1, 1, 0, 2),
      );

      var conv = root
          .appendChild(parentId: null, message: u1)
          .appendChild(parentId: 'u1', message: a1)
          .appendChild(parentId: 'u1', message: a2);

      expect(conv.activeBranch.map((m) => m.id), <String>['u1', 'a2']);
      expect(conv.siblingIdsOf('a2'), <String>['a1', 'a2']);

      conv = conv.selectBranch('a1');
      expect(conv.activeBranch.map((m) => m.id), <String>['u1', 'a1']);

      const codec = StudioConversationCodec();
      final jsonText = codec.encodeJson(conv);
      final restored = codec.decodeJson(jsonText);
      expect(restored.activeBranch.map((m) => m.id), <String>['u1', 'a1']);
      expect(restored.siblingIdsOf('a1'), <String>['a1', 'a2']);
      expect(codec.encodeMarkdown(restored), contains('First reply'));
    });

    for (final (label, extraMetrics, footer) in const [
      (
        'retains TTFT for legacy metrics',
        {'firstTokenLatencyMs': 40},
        '\n_TTFT 40 ms_\n',
      ),
      ('omits an empty legacy metrics footer', <String, Object?>{}, ''),
      (
        'shows throughput and count for runtime metrics',
        {'hasRuntimeTokenCount': true, 'firstTokenLatencyMs': 40},
        '\n_12.0 tok/s · TTFT 40 ms · 12 tokens_\n',
      ),
    ]) {
      test('Markdown export $label', () {
        const codec = StudioConversationCodec();
        final conversation = codec.decodeJson(
          jsonEncode({
            'nodes': [
              {
                'id': 'a1',
                'role': 'assistant',
                'text': 'Reply',
                'metrics': {
                  'generatedTokens': 12,
                  'elapsedMs': 1200,
                  'decodeElapsedMs': 1000,
                  ...extraMetrics,
                },
              },
            ],
          }),
        );
        expect(
          codec.encodeMarkdown(conversation),
          endsWith('## Assistant\n\nReply\n$footer'),
        );
      });
    }
  });

  group('StudioSettings runtime param mapping', () {
    test('builds LlamaCppModelParams vs LiteRtLmModelParams strictly', () {
      const settings = StudioSettings(
        contextSize: 8192,
        cacheTypeK: KvCacheType.q8_0,
        cacheTypeV: KvCacheType.q4_0,
        flashAttention: FlashAttention.disabled,
      );

      final ggufParams = settings.toModelParams(
        format: ModelFormat.gguf,
        isWeb: false,
      );
      expect(ggufParams, isA<LlamaCppModelParams>());
      expect(ggufParams.flashAttention, FlashAttention.enabled);
      expect(ggufParams.cacheTypeK, KvCacheType.q8_0);

      final litertParams = settings.toModelParams(
        format: ModelFormat.liteRtLm,
        isWeb: false,
      );
      expect(litertParams, isA<LiteRtLmModelParams>());
      expect(litertParams.contextSize, 8192);
      expect(litertParams.gpuLayers, ModelParams.maxGpuLayers);

      final litertWebParams = const StudioSettings(
        gpuLayers: 32,
        numberOfThreads: 4,
      ).toModelParams(format: ModelFormat.liteRtLm, isWeb: true);
      expect(litertWebParams.gpuLayers, ModelParams.maxGpuLayers);
      expect(litertWebParams.numberOfThreads, 0);
    });
  });

  group('BootGuardService & MemoryFitEstimator', () {
    test(
      'detects interrupted model load and clears sentinel on next boot',
      () async {
        final kv = InMemoryKeyValueStore();
        final guard = BootGuardService(kv);

        expect(await guard.inspectStartupAndClear(), isNull);
        await guard.beginModelLoad(
          modelName: 'Gemma 4 31B',
          modelIdOrPath: 'gemma-31b',
        );

        final alert = await guard.inspectStartupAndClear();
        expect(alert, isNotNull);
        expect(alert!.modelName, 'Gemma 4 31B');
        expect(await guard.inspectStartupAndClear(), isNull);
      },
    );

    test('classifies GPU fit and hybrid CPU/GPU offload', () {
      final fits = MemoryFitEstimator.evaluate(
        modelSizeBytes: 800 * 1024 * 1024,
        requestedContextSize: 4096,
        cacheTypeK: KvCacheType.f16,
        cacheTypeV: KvCacheType.f16,
        vramFreeBytes: 8 * 1024 * 1024 * 1024,
      );
      expect(fits.status, MemoryFitStatus.fitsInVram);
      expect(fits.recommendedGpuLayers, 99);

      final hybrid = MemoryFitEstimator.evaluate(
        modelSizeBytes: 8 * 1024 * 1024 * 1024,
        requestedContextSize: 8192,
        cacheTypeK: KvCacheType.f16,
        cacheTypeV: KvCacheType.f16,
        vramFreeBytes: 5 * 1024 * 1024 * 1024,
      );
      expect(hybrid.status, MemoryFitStatus.hybridCpuGpu);
      expect(hybrid.recommendedGpuLayers, lessThan(99));
    });

    test('counts the multimodal projector in the footprint and the fit', () {
      MemoryFitAssessment evaluate({int projectorSizeBytes = 0}) =>
          MemoryFitEstimator.evaluate(
            modelSizeBytes: 2 * _gib,
            projectorSizeBytes: projectorSizeBytes,
            requestedContextSize: 4096,
            cacheTypeK: KvCacheType.f16,
            cacheTypeV: KvCacheType.f16,
            vramFreeBytes: 4 * _gib,
          );

      final withoutProjector = evaluate();
      final withProjector = evaluate(projectorSizeBytes: 1200 * _mib);

      expect(withoutProjector.status, MemoryFitStatus.fitsInVram);
      expect(withProjector.status, MemoryFitStatus.tightMemory);
      expect(
        evaluate(projectorSizeBytes: -_gib).estimatedTotalBytes,
        withoutProjector.estimatedTotalBytes,
        reason: 'a negative projector size is ignored',
      );
      final hybrid = evaluate(projectorSizeBytes: 2 * _gib);
      expect(
        hybrid.status,
        MemoryFitStatus.hybridCpuGpu,
        reason: 'weights plus projector no longer fit in usable memory',
      );
      expect(hybrid.recommendedGpuLayers, 34);
      expect(
        withProjector.estimatedTotalBytes -
            withoutProjector.estimatedTotalBytes,
        1200 * _mib,
      );
    });

    test('counts the projector on Web too', () {
      MemoryFitAssessment evaluate({int projectorSizeBytes = 0}) =>
          MemoryFitEstimator.evaluate(
            modelSizeBytes: 3 * _gib ~/ 2,
            projectorSizeBytes: projectorSizeBytes,
            requestedContextSize: 2048,
            cacheTypeK: KvCacheType.f16,
            cacheTypeV: KvCacheType.f16,
            isWeb: true,
          );

      expect(evaluate().status, MemoryFitStatus.fitsInVram);
      expect(
        evaluate(projectorSizeBytes: 1200 * _mib).status,
        MemoryFitStatus.tightMemory,
      );
    });

    test('flags Gemma 4 E2B with its projector on a shared-memory phone', () {
      // The phone reports 8 GiB of RAM, about 3 GiB available, and a
      // unified-memory figure far above that.
      MemoryFitAssessment evaluate({
        int systemRamAvailableBytes = 3 * _gib,
        int systemRamTotalBytes = 8 * _gib,
        bool sharedSystemMemory = true,
      }) => MemoryFitEstimator.evaluate(
        modelSizeBytes: 3043932288,
        projectorSizeBytes: 985654080,
        requestedContextSize: 8192,
        cacheTypeK: KvCacheType.f16,
        cacheTypeV: KvCacheType.f16,
        vramFreeBytes: 12 * _gib,
        systemRamAvailableBytes: systemRamAvailableBytes,
        systemRamTotalBytes: systemRamTotalBytes,
        sharedSystemMemory: sharedSystemMemory,
      );

      final phone = evaluate();
      expect(phone.status, MemoryFitStatus.hybridCpuGpu);
      expect(phone.availableVramBytes, 4 * _gib);

      expect(
        evaluate(systemRamAvailableBytes: 0, systemRamTotalBytes: 0).status,
        MemoryFitStatus.fitsInVram,
        reason: 'unreported RAM keeps the VRAM-only budget',
      );
      expect(
        evaluate(sharedSystemMemory: false).status,
        MemoryFitStatus.fitsInVram,
        reason: 'a discrete GPU is not bounded by host RAM',
      );
      expect(
        evaluate(
          systemRamAvailableBytes: 11 * _gib,
          systemRamTotalBytes: 16 * _gib,
        ).status,
        MemoryFitStatus.fitsInVram,
      );
    });

    test('budgets against half of total RAM when available RAM is low', () {
      final assessment = MemoryFitEstimator.evaluate(
        modelSizeBytes: 2 * _gib,
        requestedContextSize: 2048,
        cacheTypeK: KvCacheType.f16,
        cacheTypeV: KvCacheType.f16,
        systemRamAvailableBytes: 1 * _gib,
        systemRamTotalBytes: 8 * _gib,
        sharedSystemMemory: true,
      );

      expect(assessment.status, MemoryFitStatus.fitsInVram);
      expect(assessment.availableVramBytes, 4 * _gib);
    });

    test('classifies from host RAM alone when no VRAM is reported', () {
      MemoryFitAssessment evaluate(int modelSizeBytes) =>
          MemoryFitEstimator.evaluate(
            modelSizeBytes: modelSizeBytes,
            requestedContextSize: 4096,
            cacheTypeK: KvCacheType.f16,
            cacheTypeV: KvCacheType.f16,
            systemRamAvailableBytes: 6 * _gib,
            systemRamTotalBytes: 8 * _gib,
            sharedSystemMemory: true,
          );

      expect(evaluate(1 * _gib).status, MemoryFitStatus.fitsInVram);
      expect(evaluate(20 * _gib).status, MemoryFitStatus.exceedsMemory);
    });

    test('keeps the smaller of the VRAM and RAM budgets', () {
      final assessment = MemoryFitEstimator.evaluate(
        modelSizeBytes: 4 * _gib,
        requestedContextSize: 2048,
        cacheTypeK: KvCacheType.f16,
        cacheTypeV: KvCacheType.f16,
        vramFreeBytes: 3 * _gib,
        systemRamAvailableBytes: 12 * _gib,
        systemRamTotalBytes: 16 * _gib,
        sharedSystemMemory: true,
      );

      expect(assessment.availableVramBytes, 3 * _gib);
      expect(assessment.status, MemoryFitStatus.hybridCpuGpu);
    });

    test('parses /proc/meminfo', () {
      final memory = parseProcMeminfo(
        'MemTotal:        7976912 kB\n'
        'MemFree:          183132 kB\n'
        'MemAvailable:    3145728 kB\n',
      );

      expect(memory!.totalBytes, 7976912 * 1024);
      expect(memory.availableBytes, 3 * _gib);
      expect(
        parseProcMeminfo('MemTotal: 1024 kB\n')!.availableBytes,
        0,
        reason: 'old kernels have no MemAvailable',
      );
      expect(parseProcMeminfo('MemFree: 1024 kB\n'), isNull);
      expect(parseProcMeminfo(''), isNull);
    });

    test(
      'Model Hub fit uses runtime RAM and the descriptor projector',
      () async {
        final gemma = CuratedModelCatalog.byId('gemma-4-e2b-it-q4-k-s')!;
        final shell = StudioShellController(
          keyValueStore: InMemoryKeyValueStore(),
        );
        await shell.initialize();
        final storage = FakeStudioStoragePort();
        const availableRamBytes = 7312723968;
        final inference = _RuntimeSeededInferencePort(
          const StudioRuntimeSnapshot(
            systemRamTotalBytes: 12 * _gib,
            systemRamAvailableBytes: availableRamBytes,
          ),
        );
        ModelHubController hub({required bool isMobile}) => ModelHubController(
          deps: StudioStorageAndInferenceDeps(
            storagePort: storage,
            inferencePort: inference,
            shellController: shell,
          ),
          isWeb: false,
          isMobile: isMobile,
        );
        final mobileHub = hub(isMobile: true);
        final desktopHub = hub(isMobile: false);
        addTearDown(() async {
          await mobileHub.dispose();
          await desktopHub.dispose();
          await shell.dispose();
          await storage.dispose();
          await inference.dispose();
        });

        final phone = mobileHub.evaluateFit(gemma);
        final expected = MemoryFitEstimator.evaluate(
          modelSizeBytes: 3043932288,
          projectorSizeBytes: 985654080,
          requestedContextSize: 8192,
          cacheTypeK: KvCacheType.f16,
          cacheTypeV: KvCacheType.f16,
          systemRamTotalBytes: 12 * _gib,
          systemRamAvailableBytes: availableRamBytes,
          sharedSystemMemory: true,
          minRamGb: gemma.minRamGb,
        );
        expect(
          (
            phone.estimatedTotalBytes,
            phone.status,
            phone.recommendedContextSize,
          ),
          (expected.estimatedTotalBytes, MemoryFitStatus.fitsInVram, 8192),
        );
        final qwen = CuratedModelCatalog.byId('qwen3.8-27b-ud-q4-k-xl')!;
        expect(qwen.sizeBytes, 17659407264 + 927607488);
        expect(qwen.projectorCompanion?.sizeBytes, 927607488);

        inference.seed(
          const StudioRuntimeSnapshot(
            vramTotalBytes: 12 * _gib,
            vramFreeBytes: 12 * _gib,
            systemRamTotalBytes: 8 * _gib,
            systemRamAvailableBytes: 5 * _gib,
          ),
        );
        final smallerPhone = mobileHub.evaluateFit(gemma);
        expect(smallerPhone.status, MemoryFitStatus.tightMemory);
        expect(smallerPhone.availableVramBytes, 5 * _gib);
        // Desktop before the first load: no devices are registered yet, which
        // must not read as "shared memory".
        final unprobed = desktopHub.evaluateFit(gemma);
        expect(unprobed.status, MemoryFitStatus.fitsInVram);
        expect(unprobed.availableVramBytes, 12 * _gib);

        GpuDeviceInfo device(GpuDeviceType type) => GpuDeviceInfo(
          backend: GpuBackend.vulkan,
          mainGpu: 0,
          name: 'Vulkan0',
          description: type.name,
          deviceId: '',
          type: type,
          memoryFreeBytes: 12 * _gib,
          memoryTotalBytes: 12 * _gib,
        );
        StudioRuntimeSnapshot probed(GpuDeviceType type) =>
            StudioRuntimeSnapshot(
              vramTotalBytes: 12 * _gib,
              vramFreeBytes: 12 * _gib,
              systemRamTotalBytes: 8 * _gib,
              systemRamAvailableBytes: 5 * _gib,
              gpuDevices: <GpuDeviceInfo>[device(type)],
            );

        inference.seed(probed(GpuDeviceType.integratedGpu));
        final integrated = desktopHub.evaluateFit(gemma);
        expect(integrated.status, MemoryFitStatus.tightMemory);
        expect(integrated.availableVramBytes, 5 * _gib);

        inference.seed(probed(GpuDeviceType.discreteGpu));
        final discrete = desktopHub.evaluateFit(gemma);
        expect(discrete.status, MemoryFitStatus.fitsInVram);
        expect(discrete.availableVramBytes, 12 * _gib);
        expect(
          mobileHub.evaluateFit(gemma).availableVramBytes,
          5 * _gib,
          reason: 'a phone is bounded by RAM whatever its GPU list says',
        );

        inference.seed(
          StudioRuntimeSnapshot(
            vramTotalBytes: 12 * _gib,
            vramFreeBytes: 12 * _gib,
            systemRamTotalBytes: 8 * _gib,
            systemRamAvailableBytes: 5 * _gib,
            gpuDevices: <GpuDeviceInfo>[
              device(GpuDeviceType.integratedGpu),
              device(GpuDeviceType.discreteGpu),
            ],
          ),
        );
        expect(
          desktopHub.evaluateFit(gemma).availableVramBytes,
          12 * _gib,
          reason: 'one discrete GPU among the devices keeps the VRAM budget',
        );
        expect(
          mobileHub.evaluateFit(gemma).status,
          MemoryFitStatus.tightMemory,
        );

        inference.seed(
          const StudioRuntimeSnapshot(
            systemRamTotalBytes: 16 * _gib,
            systemRamAvailableBytes: _gib ~/ 2,
          ),
        );
        expect(mobileHub.evaluateFit(gemma).status, MemoryFitStatus.fitsInVram);
      },
    );

    test('load and unload snapshots carry the current host RAM', () async {
      final directory = Directory.systemTemp.createTempSync('studio_ram_');
      addTearDown(() => directory.deleteSync(recursive: true));
      final modelPath = '${directory.path}/model.gguf';
      File(modelPath).writeAsBytesSync(const <int>[0]);
      var availableBytes = 3 * _gib;
      final port = DirectLlamaInferencePort(
        backend: FakeSpeculativeFallbackBackend(),
        systemMemoryReader: () =>
            SystemMemory(totalBytes: 8 * _gib, availableBytes: availableBytes),
      );
      addTearDown(port.dispose);

      await port.loadModel(
        assets: ResolvedModelAssets(
          descriptor: StudioModelDescriptor(
            id: 'ram',
            name: 'RAM fixture',
            description: 'Host RAM in load snapshots',
            category: StudioModelCategory.chat,
            filename: 'model.gguf',
            sourceUri: modelPath,
          ),
          primarySource: ModelSource.path(modelPath),
        ),
        settings: const StudioSettings(),
        isWeb: false,
      );
      expect(port.runtimeStore.state.isReady, isTrue);
      expect(port.runtimeStore.state.systemRamTotalBytes, 8 * _gib);
      expect(port.runtimeStore.state.systemRamAvailableBytes, 3 * _gib);

      availableBytes = 2 * _gib;
      await port.unloadModel();
      expect(port.runtimeStore.state.phase, StudioEnginePhase.unloaded);
      expect(port.runtimeStore.state.systemRamTotalBytes, 8 * _gib);
      expect(port.runtimeStore.state.systemRamAvailableBytes, 2 * _gib);
    });

    test('DirectLlamaInferencePort publishes host RAM diagnostics', () async {
      var reads = 0;
      final port = DirectLlamaInferencePort(
        backend: FakeSpeculativeFallbackBackend(),
        systemMemoryReader: () {
          reads++;
          return const SystemMemory(
            totalBytes: 8 * _gib,
            availableBytes: 3 * _gib,
          );
        },
      );
      addTearDown(port.dispose);

      await port.refreshHardwareDiagnostics();

      expect(reads, 1);
      expect(port.runtimeStore.state.systemRamTotalBytes, 8 * _gib);
      expect(port.runtimeStore.state.systemRamAvailableBytes, 3 * _gib);

      final failing = DirectLlamaInferencePort(
        backend: FakeSpeculativeFallbackBackend(),
        systemMemoryReader: () => throw const FileSystemException('denied'),
      );
      addTearDown(failing.dispose);
      await failing.refreshHardwareDiagnostics();
      expect(failing.runtimeStore.state.systemRamTotalBytes, 0);
    });
  });

  group('DirectLlamaInferencePort speculative decoding compatibility', () {
    test('resolveTurnGenerationParams gates media, grammar, and budgets', () {
      const capabilities = LlamaEngineCapabilities(
        isSupported: true,
        runtime: LlamaRuntime.llamaCpp,
        supportsThinkingBudget: true,
        supportsPenalty: true,
      );
      const specConfig = SpeculativeDecodingConfig.mtp();
      const specBase = GenerationParams(
        maxTokens: 1024,
        speculativeDecoding: true,
        speculativeDecodingConfig: specConfig,
      );

      final withMedia = DirectLlamaInferencePort.resolveTurnGenerationParams(
        baseGenParams: specBase,
        capabilities: capabilities,
        hasMediaParts: true,
        hasResponseFormat: false,
        effectiveBudgetTokens: 512,
        explicitThinkingBudgetTokens: 0,
      );
      expect(withMedia.speculativeDecoding, isFalse);
      expect(withMedia.speculativeDecodingConfig, isNull);
      expect(withMedia.thinkingBudget, isNull);

      final withSchema = DirectLlamaInferencePort.resolveTurnGenerationParams(
        baseGenParams: specBase,
        capabilities: capabilities,
        hasMediaParts: false,
        hasResponseFormat: true,
        effectiveBudgetTokens: 512,
        explicitThinkingBudgetTokens: 0,
      );
      expect(withSchema.speculativeDecoding, isFalse);
      expect(withSchema.speculativeDecodingConfig, isNull);
      expect(withSchema.thinkingBudget, isNull);

      final withDefaultThinking =
          DirectLlamaInferencePort.resolveTurnGenerationParams(
            baseGenParams: specBase,
            capabilities: capabilities,
            hasMediaParts: false,
            hasResponseFormat: false,
            effectiveBudgetTokens: 512,
            explicitThinkingBudgetTokens: 0,
          );
      expect(withDefaultThinking.speculativeDecoding, isTrue);
      expect(withDefaultThinking.speculativeDecodingConfig, specConfig);
      expect(withDefaultThinking.thinkingBudget, isNull);

      final withExplicitCap =
          DirectLlamaInferencePort.resolveTurnGenerationParams(
            baseGenParams: specBase,
            capabilities: capabilities,
            hasMediaParts: false,
            hasResponseFormat: false,
            effectiveBudgetTokens: 256,
            explicitThinkingBudgetTokens: 256,
          );
      expect(withExplicitCap.speculativeDecoding, isFalse);
      expect(withExplicitCap.speculativeDecodingConfig, isNull);
      expect(withExplicitCap.thinkingBudget?.maxTokens, 256);
    });

    const settings = StudioSettings(
      speculativeMode: StudioSpeculativeMode.mtp,
      toolsEnabled: false,
      thinkingEnabled: true,
    );

    final mtpFailure = LlamaSpeculativeDecodingUnsupportedException(
      'Speculative session setup failed.',
      strategies: [SpeculativeDecodingStrategy.mtp],
    );

    Future<(DirectLlamaInferencePort, FakeSpeculativeFallbackBackend)>
    loadSpeculativePort({
      LlamaUnsupportedException? failure,
      String architecture = 'gemma4',
    }) async {
      final tempDir = await Directory.systemTemp.createTemp(
        'studio_spec_test_',
      );
      final dummyFile = File('${tempDir.path}/gemma-4-test.gguf')
        ..writeAsBytesSync(<int>[0x47, 0x47, 0x55, 0x46]);

      final backend = _LlamaCppSpeculativeBackend()
        ..speculativeFailure = failure
        ..architecture = architecture;
      final port = DirectLlamaInferencePort(backend: backend);
      addTearDown(() => tempDir.delete(recursive: true));
      addTearDown(port.dispose);
      final descriptor = StudioModelDescriptor(
        id: 'test-gemma-4',
        name: 'Test Gemma 4',
        publisher: 'Local',
        description: 'Test model',
        category: StudioModelCategory.chat,
        filename: 'gemma-4-test.gguf',
        sourceUri: dummyFile.path,
        sizeBytes: 1024,
      );
      final assets = ResolvedModelAssets(
        descriptor: descriptor,
        primarySource: ModelSource.parse(dummyFile.path),
      );
      await port.loadModel(assets: assets, settings: settings, isWeb: false);
      return (port, backend);
    }

    StudioTurnRequest textRequest({StudioSettings? turnSettings}) =>
        StudioTurnRequest(
          history: <StudioMessage>[
            StudioMessage(
              id: 'u1',
              role: StudioRole.user,
              text: 'hi',
              createdAt: DateTime.utc(2026, 1, 1),
            ),
          ],
          settings: turnSettings ?? settings,
          systemPrompt: '',
        );

    test(
      'streamTurn reports a typed MTP failure before the plain retry',
      () async {
        final (port, backend) = await loadSpeculativePort(failure: mtpFailure);
        final textOnlyEvents = await port.streamTurn(textRequest()).toList();

        expect(backend.recordedSpeculativeFlags, <bool>[true, false]);
        final fallback = textOnlyEvents
            .whereType<StudioSpeculativeFallbackEvent>()
            .single;
        expect(fallback.requestedMode, StudioSpeculativeMode.mtp);
        expect(fallback.hint, contains('external drafter'));
        expect(fallback.hint, contains('15.7 tok/s'));
        expect(textOnlyEvents.first, same(fallback));
        final completed = textOnlyEvents
            .whereType<StudioTurnCompletedEvent>()
            .single
            .result;
        expect(completed.text, 'hello');

        final plainEvents = await port
            .streamTurn(
              textRequest(
                turnSettings: settings.copyWith(
                  speculativeMode: StudioSpeculativeMode.off,
                ),
              ),
            )
            .toList();
        expect(backend.recordedSpeculativeFlags, <bool>[true, false, false]);
        expect(
          plainEvents.whereType<StudioSpeculativeFallbackEvent>(),
          isEmpty,
        );
      },
    );

    test(
      'streamTurn omits the MTP fallback notice for prior image history',
      () async {
        final (port, backend) = await loadSpeculativePort(failure: mtpFailure);
        final request = StudioTurnRequest(
          history: <StudioMessage>[
            StudioMessage(
              id: 'u1',
              role: StudioRole.user,
              text: 'describe this image',
              createdAt: DateTime.utc(2026, 1, 1),
              attachments: <StudioAttachment>[
                StudioAttachment(
                  id: 'att1',
                  kind: StudioAttachmentKind.image,
                  name: 'photo.png',
                  bytes: Uint8List.fromList(<int>[1, 2, 3]),
                ),
              ],
            ),
            StudioMessage(
              id: 'a1',
              role: StudioRole.assistant,
              text: 'A still life photo.',
              createdAt: DateTime.utc(2026, 1, 1, 0, 1),
            ),
            StudioMessage(
              id: 'u2',
              role: StudioRole.user,
              text: 'hi',
              createdAt: DateTime.utc(2026, 1, 1, 0, 2),
            ),
          ],
          settings: settings,
          systemPrompt: '',
        );

        final multimodalHistoryEvents = await port.streamTurn(request).toList();
        expect(backend.recordedSpeculativeFlags, <bool>[false]);
        expect(
          multimodalHistoryEvents.whereType<StudioSpeculativeFallbackEvent>(),
          isEmpty,
        );
        final multimodalCompleted = multimodalHistoryEvents
            .whereType<StudioTurnCompletedEvent>()
            .single
            .result;
        expect(multimodalCompleted.text, 'hello');

        final mtpEvents = await port.streamTurn(textRequest()).toList();
        expect(
          mtpEvents.whereType<StudioSpeculativeFallbackEvent>(),
          hasLength(1),
        );
        final laterEvents = await port.streamTurn(request).toList();
        expect(backend.recordedSpeculativeFlags, <bool>[
          false,
          true,
          false,
          false,
        ]);
        expect(
          laterEvents.whereType<StudioSpeculativeFallbackEvent>(),
          isEmpty,
        );
        expect(
          laterEvents.whereType<StudioTurnCompletedEvent>().single.result.text,
          'hello',
        );
      },
    );

    test(
      'streamTurn omits the MTP fallback notice for N-gram Simple',
      () async {
        final (port, backend) = await loadSpeculativePort(failure: mtpFailure);
        final mtpEvents = await port.streamTurn(textRequest()).toList();
        expect(
          mtpEvents.whereType<StudioSpeculativeFallbackEvent>(),
          hasLength(1),
        );

        final ngramSettings = settings.copyWith(
          speculativeMode: StudioSpeculativeMode.ngramSimple,
        );
        expect(
          ngramSettings
              .toGenerationParams(
                capabilities: port.runtimeStore.state.capabilities!,
              )
              .isSpeculativeDecodingEnabled,
          isTrue,
        );
        final ngramEvents = await port
            .streamTurn(textRequest(turnSettings: ngramSettings))
            .toList();
        expect(backend.recordedSpeculativeFlags, <bool>[true, false, false]);
        expect(
          ngramEvents.whereType<StudioSpeculativeFallbackEvent>(),
          isEmpty,
        );
        expect(
          ngramEvents.whereType<StudioTurnCompletedEvent>().single.result.text,
          'hello',
        );
      },
    );

    test('streamTurn keeps accepted MTP enabled without a notice', () async {
      final (port, backend) = await loadSpeculativePort();
      final supportedEvents = await port.streamTurn(textRequest()).toList();
      expect(backend.recordedSpeculativeFlags, <bool>[true]);
      expect(
        supportedEvents.whereType<StudioSpeculativeFallbackEvent>(),
        isEmpty,
      );
      expect(
        supportedEvents
            .whereType<StudioTurnCompletedEvent>()
            .single
            .result
            .text,
        'hello',
      );
    });

    for (final (label, failure) in [
      (
        'unsupported schema',
        LlamaUnsupportedException('Canonical JSON Schema is unsupported.'),
      ),
      (
        'missing native speculative API',
        LlamaUnsupportedException(
          'This native build lacks the speculative API.',
        ),
      ),
      (
        'typed non-MTP failure',
        LlamaSpeculativeDecodingUnsupportedException(
          'Speculative session setup failed.',
          strategies: [SpeculativeDecodingStrategy.ngramSimple],
        ),
      ),
    ]) {
      test('streamTurn retries silently after $label', () async {
        final (port, backend) = await loadSpeculativePort(failure: failure);
        final events = await port.streamTurn(textRequest()).toList();
        expect(backend.recordedSpeculativeFlags, <bool>[true, false]);
        expect(
          events.whereType<StudioSpeculativeFallbackEvent>(),
          isEmpty,
          reason: failure.message,
        );
        expect(
          events.whereType<StudioTurnCompletedEvent>().single.result.text,
          'hello',
        );
        final laterEvents = await port.streamTurn(textRequest()).toList();
        expect(
          laterEvents.whereType<StudioSpeculativeFallbackEvent>(),
          isEmpty,
        );
      });
    }

    test(
      'streamTurn omits Gemma guidance for a non-Gemma MTP fallback',
      () async {
        final (port, _) = await loadSpeculativePort(
          failure: mtpFailure,
          architecture: 'qwen3',
        );
        final otherModelEvents = await port.streamTurn(textRequest()).toList();
        final otherModelFallback = otherModelEvents
            .whereType<StudioSpeculativeFallbackEvent>()
            .single;
        expect(otherModelFallback.requestedMode, StudioSpeculativeMode.mtp);
        expect(otherModelFallback.hint, isNull);
      },
    );
  });

  group('Extended runtime settings, catalog & history', () {
    test(
      'Curated catalog includes Qwen3.8 27B Coding first and applies thinkingBudgetTokens preset on activation',
      () async {
        final qwen38 = CuratedModelCatalog.byId('qwen3.8-27b-ud-q4-k-xl');
        expect(qwen38, isNotNull);
        expect(qwen38!.isRecommended, isTrue);
        expect(qwen38.supportsVision, isTrue);
        expect(qwen38.supportsToolCalling, isTrue);
        expect(qwen38.supportsThinking, isTrue);
        expect(qwen38.preset.thinkingBudgetTokens, 512);

        final qwen36 = CuratedModelCatalog.byId('qwen3.6-27b-ud-q4-k-xl');
        expect(qwen36, isNotNull);
        expect(qwen36!.isRecommended, isFalse);
        expect(qwen36.preset.thinkingBudgetTokens, 512);

        final kv = InMemoryKeyValueStore();
        final shell = StudioShellController(keyValueStore: kv);
        await shell.initialize();
        final storage = FakeStudioStoragePort();
        final inference = UnloadedThenReadyInferencePort();
        final hub = ModelHubController(
          deps: StudioStorageAndInferenceDeps(
            storagePort: storage,
            inferencePort: inference,
            shellController: shell,
          ),
          isWeb: false,
          isMobile: false,
        );
        await hub.initialize();

        await hub.activateChatModel(qwen38);
        expect(shell.state.settings.activeModelId, 'qwen3.8-27b-ud-q4-k-xl');
        expect(shell.state.settings.thinkingBudgetTokens, 512);

        await hub.dispose();
        await shell.dispose();
        await storage.dispose();
        await inference.dispose();
      },
    );

    test(
      'StudioSettings maps extended LlamaCppModelParams, sanitizes moeCacheBytes, and maps presencePenalty',
      () {
        const settings = StudioSettings(
          presencePenalty: 0.45,
          numberOfThreads: 8,
          numberOfThreadsBatch: 12,
          batchSize: 2048,
          microBatchSize: 512,
          maxParallelSequences: 3,
          useMmap: false,
          useMlock: true,
          kvUnified: true,
          ropeFrequencyBase: 1000000.0,
          ropeFrequencyScale: 0.5,
          cpuMoeLayers: 0,
          moeCacheBytes: 1024 * 1024 * 512,
        );

        final roundTrip = StudioSettings.fromJson(settings.toJson());
        expect(roundTrip.presencePenalty, 0.45);
        expect(roundTrip.batchSize, 2048);
        expect(roundTrip.microBatchSize, 512);
        expect(roundTrip.maxParallelSequences, 3);
        expect(roundTrip.useMmap, isFalse);
        expect(roundTrip.useMlock, isTrue);
        expect(roundTrip.kvUnified, isTrue);
        expect(roundTrip.ropeFrequencyBase, 1000000.0);
        expect(roundTrip.ropeFrequencyScale, 0.5);

        final nativeParams =
            roundTrip.toModelParams(format: ModelFormat.gguf, isWeb: false)
                as LlamaCppModelParams;
        expect(nativeParams.numberOfThreads, 8);
        expect(nativeParams.numberOfThreadsBatch, 12);
        expect(nativeParams.batchSize, 2048);
        expect(nativeParams.microBatchSize, 512);
        expect(nativeParams.maxParallelSequences, 3);
        expect(nativeParams.useMmap, isFalse);
        expect(nativeParams.useMlock, isTrue);
        expect(nativeParams.kvUnified, isTrue);
        expect(nativeParams.ropeFrequencyBase, 1000000.0);
        expect(nativeParams.ropeFrequencyScale, 0.5);
        // Sanitized to 0 when cpuMoeLayers == 0 so ModelParams.validate() never throws.
        expect(nativeParams.moeCacheBytes, 0);
        expect(() => nativeParams.validate(), returnsNormally);

        final moeEnabledParams =
            roundTrip
                    .copyWith(cpuMoeLayers: 16)
                    .toModelParams(format: ModelFormat.gguf, isWeb: false)
                as LlamaCppModelParams;
        expect(moeEnabledParams.cpuMoeLayers, 16);
        expect(moeEnabledParams.moeCacheBytes, 1024 * 1024 * 512);
        expect(() => moeEnabledParams.validate(), returnsNormally);

        final webParams =
            roundTrip.toModelParams(format: ModelFormat.gguf, isWeb: true)
                as LlamaCppModelParams;
        expect(webParams.batchSize, 2048);
        expect(webParams.microBatchSize, 512);
        expect(webParams.useMmap, isTrue);
        expect(webParams.useMlock, isFalse);

        final genParams = roundTrip.toGenerationParams(
          capabilities: const LlamaEngineCapabilities(
            isSupported: true,
            runtime: LlamaRuntime.llamaCpp,
            supportsPresencePenalty: true,
          ),
        );
        expect(genParams.presencePenalty, 0.45);
      },
    );

    test(
      'DirectLlamaInferencePort runExclusiveOnEngine blocks concurrent cross-workspace access cleanly',
      () async {
        final backend = FakeSpeculativeFallbackBackend();
        final port = DirectLlamaInferencePort(backend: backend);
        addTearDown(port.dispose);

        final gate = Completer<void>();
        final firstOp = port.runExclusiveOnEngine<String>('Chat generation', (
          _,
        ) async {
          await gate.future;
          return 'done';
        });

        expect(port.isBusy, isTrue);
        expect(port.activeOperationLabel, 'Chat generation');
        await expectLater(
          () => port.runExclusiveOnEngine<void>(
            'Playground benchmark',
            (_) async {},
          ),
          throwsA(
            isA<LlamaStateException>().having(
              (LlamaStateException e) => e.message,
              'message',
              contains('currently busy (Chat generation)'),
            ),
          ),
        );

        gate.complete();
        expect(await firstOp, 'done');
        expect(port.isBusy, isFalse);
      },
    );

    test(
      'Image/Speech controllers cap in-memory history at 24 items and StudioSettings tracks reload signature',
      () async {
        final storage = FakeStudioStoragePort();
        final imageCtrl = ImageWorkspaceController(
          storagePort: storage,
          imagePort: CountingMockImagePort(),
          isWeb: false,
          isMobile: false,
        );
        final speechCtrl = SpeechWorkspaceController(
          storagePort: storage,
          ttsPort: CountingMockTtsSpeechPort(),
          isWeb: false,
          isMobile: false,
        );
        addTearDown(() async {
          await imageCtrl.dispose();
          await speechCtrl.dispose();
          await storage.dispose();
        });

        await imageCtrl.loadModel(imageCtrl.availableModels.first);
        for (var i = 0; i < 28; i++) {
          await imageCtrl.generate(prompt: 'Prompt $i');
        }
        expect(
          imageCtrl.state.gallery.length,
          ImageWorkspaceController.maxGalleryItems,
        );
        final firstImgId = imageCtrl.state.gallery.first.id;
        imageCtrl.removeGalleryItem(firstImgId);
        expect(
          imageCtrl.state.gallery.length,
          ImageWorkspaceController.maxGalleryItems - 1,
        );
        imageCtrl.clearGallery();
        expect(imageCtrl.state.gallery, isEmpty);

        await speechCtrl.loadTtsModel(speechCtrl.availableTtsModels.first);
        for (var i = 0; i < 27; i++) {
          await speechCtrl.synthesizeText(text: 'Line $i');
        }
        expect(
          speechCtrl.state.synthesizedHistory.length,
          SpeechWorkspaceController.maxHistoryItems,
        );
        expect(
          speechCtrl.state.synthesizedHistory.map((clip) => clip.id).toSet(),
          hasLength(SpeechWorkspaceController.maxHistoryItems),
        );
        final firstClipId = speechCtrl.state.synthesizedHistory.first.id;
        speechCtrl.removeSynthesizedClip(firstClipId);
        expect(
          speechCtrl.state.synthesizedHistory.length,
          SpeechWorkspaceController.maxHistoryItems - 1,
        );
        speechCtrl.clearSynthesizedHistory();
        expect(speechCtrl.state.synthesizedHistory, isEmpty);

        // Verify unapplied engine reload signature & sampling reset.
        const baseSettings = StudioSettings(temperature: 1.4, topK: 90);
        final loadedSnap = StudioRuntimeSnapshot(
          phase: StudioEnginePhase.ready,
          loadedEngineSignature: baseSettings.engineLoadSignature(isWeb: false),
        );
        expect(
          loadedSnap.hasUnappliedEngineChanges(baseSettings, isWeb: false),
          isFalse,
        );
        final editedEngine = baseSettings.copyWith(batchSize: 2048);
        expect(
          loadedSnap.hasUnappliedEngineChanges(editedEngine, isWeb: false),
          isTrue,
        );
        final reset = editedEngine.resetSamplingDefaults();
        expect(reset.temperature, const StudioSettings().temperature);
        expect(reset.topK, const StudioSettings().topK);
        expect(reset.batchSize, 2048);
      },
    );
    test(
      'StudioSettings applies and detects Fast/Balanced/Quality hardware presets and persists inspectorExpertMode',
      () {
        const defaults = StudioSettings();
        expect(defaults.inspectorExpertMode, isFalse);

        final fast = defaults.applyHardwarePreset(StudioHardwarePreset.fast);
        expect(fast.activeHardwarePreset, StudioHardwarePreset.fast);
        expect(fast.contextSize, 2048);
        expect(fast.cacheTypeK, KvCacheType.q8_0);
        expect(fast.cacheTypeV, KvCacheType.q8_0);
        expect(fast.flashAttention, FlashAttention.enabled);

        final balanced = fast.applyHardwarePreset(
          StudioHardwarePreset.balanced,
        );
        expect(balanced.activeHardwarePreset, StudioHardwarePreset.balanced);
        expect(balanced.contextSize, 4096);
        expect(balanced.cacheTypeK, KvCacheType.f16);
        expect(balanced.cacheTypeV, KvCacheType.f16);

        final quality = balanced.applyHardwarePreset(
          StudioHardwarePreset.quality,
        );
        expect(quality.activeHardwarePreset, StudioHardwarePreset.quality);
        expect(quality.contextSize, 16384);
        expect(quality.cacheTypeK, KvCacheType.f16);
        expect(quality.cacheTypeV, KvCacheType.f16);
        expect(quality.flashAttention, FlashAttention.enabled);

        final expert = quality.copyWith(inspectorExpertMode: true);
        final decoded = StudioSettings.fromJson(expert.toJson());
        expect(decoded.inspectorExpertMode, isTrue);
        expect(decoded.activeHardwarePreset, StudioHardwarePreset.quality);
      },
    );
  });
}

class _RuntimeSeededInferencePort extends UnloadedThenReadyInferencePort {
  _RuntimeSeededInferencePort(StudioRuntimeSnapshot initial)
    : _store = StateStore<StudioRuntimeSnapshot>(initial);

  final StateStore<StudioRuntimeSnapshot> _store;

  void seed(StudioRuntimeSnapshot snapshot) => _store.set(snapshot);

  @override
  ReadOnlyStore<StudioRuntimeSnapshot> get runtimeStore => _store;

  @override
  Future<void> dispose() async {
    await _store.dispose();
    await super.dispose();
  }
}
