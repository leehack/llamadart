import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

const _settings = StudioSettings(thinkingEnabled: false, toolsEnabled: true);
const _answer = ['The first batch. ', 'The second batch.'];

void main() {
  Future<(DirectLlamaInferencePort, ResolvedModelAssets)> createPort(
    _MetricsBackend backend,
  ) async {
    final directory = await Directory.systemTemp.createTemp('studio_metrics_');
    addTearDown(() => directory.delete(recursive: true));
    final filename = backend.runtime == LlamaRuntime.liteRtLm
        ? 'model.litertlm'
        : 'model.gguf';
    final file = await File(
      '${directory.path}/$filename',
    ).writeAsString('GGUF');
    final port = DirectLlamaInferencePort(backend: backend);
    addTearDown(port.dispose);
    final assets = ResolvedModelAssets(
      descriptor: StudioModelDescriptor(
        id: 'test',
        name: 'Test',
        description: 'Scripted metrics model',
        category: StudioModelCategory.chat,
        filename: filename,
        sourceUri: file.path,
      ),
      primarySource: ModelSource.path(file.path),
    );
    return (port, assets);
  }

  Future<List<StudioTurnEvent>> runTurn(
    _MetricsBackend backend, {
    StudioSettings settings = _settings,
    ToolDefinition? tool,
    void Function(StudioRuntimeSnapshot)? onLoaded,
    void Function(StudioRuntimeSnapshot)? onCompleted,
    void Function(DirectLlamaInferencePort)? beforeTurn,
  }) async {
    final (port, assets) = await createPort(backend);
    await port.loadModel(assets: assets, settings: settings, isWeb: false);
    beforeTurn?.call(port);
    expect(port.engine.runtime, backend.runtime);
    onLoaded?.call(port.runtimeStore.state);
    final events = await port
        .streamTurn(
          StudioTurnRequest(
            history: [
              StudioMessage(
                id: 'user',
                role: StudioRole.user,
                text: 'Respond to the user.',
                createdAt: DateTime.utc(2026),
              ),
            ],
            settings: settings,
            includeBuiltInTools: false,
            extraTools: [?tool],
          ),
        )
        .toList();
    onCompleted?.call(port.runtimeStore.state);
    return events;
  }

  StudioTurnRequest greeting(String system) => StudioTurnRequest(
    history: [
      StudioMessage(
        id: 'user',
        role: StudioRole.user,
        text: 'Hello!',
        createdAt: DateTime.utc(2026),
      ),
    ],
    settings: _settings.copyWith(toolsEnabled: false),
    systemPrompt: system,
  );

  test(
    'a LiteRT-LM creation failure is reported during explicit load',
    () async {
      final backend = _TextEngineBackend()..failCreation = true;
      final (port, assets) = await createPort(backend);
      await expectLater(
        port.loadModel(assets: assets, settings: _settings, isWeb: false),
        throwsA(isA<LlamaModelException>()),
      );
      expect(port.runtimeStore.state.phase, StudioEnginePhase.error);
      expect(port.isEngineReady, isFalse);
      expect(backend.creations, 1);
      expect(backend.frees, 1);
      backend.failCreation = false;
      await port.loadModel(assets: assets, settings: _settings, isWeb: false);
      expect(port.isEngineReady, isTrue);
      expect(backend.creations, 2);
    },
  );

  test(
    'explicit LiteRT-LM load prepares the settings used by first Send',
    () async {
      final backend = _TextEngineBackend();
      final (port, assets) = await createPort(backend);
      final (hub, _, shell, _) = await _prefixWorkspace(port);
      await shell.updateSettings(
        (s) => s.copyWith(
          speculativeMode: StudioSpeculativeMode.mtp,
          thinkingEnabled: false,
        ),
      );

      await hub.activateChatModel(assets.descriptor, applyModelPreset: false);
      expect(backend.creations, 0);
      await hub.reloadActiveModel();
      expect(backend.creations, 1);
      expect(backend.activeSpeculation, isTrue);
      final request = StudioTurnRequest(
        history: greeting('').history,
        settings: shell.currentSettings,
      );
      expect(
        (await port.streamTurn(request).toList())
            .whereType<StudioTurnCompletedEvent>(),
        hasLength(1),
      );
      expect(backend.creations, 1);

      await shell.updateSettings(
        (s) => s.copyWith(
          contextSize: 2048,
          speculativeMode: StudioSpeculativeMode.off,
        ),
      );
      await hub.reloadActiveModel();
      expect(backend.creations, 2);
      expect(backend.activeSpeculation, isFalse);
      expect(backend.loadedContext, 2048);
    },
  );

  for (final (label, settings) in [
    ('repetition', _settings.copyWith(penalty: 1.2)),
    ('presence', _settings.copyWith(presencePenalty: 0.2)),
  ]) {
    test(
      'explicit load prepares without MTP for a custom $label penalty',
      () async {
        final backend = _TextEngineBackend(supportsPenalties: true);
        final (port, assets) = await createPort(backend);

        await port.loadModel(
          assets: assets,
          settings: settings.copyWith(
            speculativeMode: StudioSpeculativeMode.mtp,
          ),
          isWeb: false,
        );

        expect(backend.creations, 1);
        expect(backend.activeSpeculation, isFalse);
      },
    );
  }

  test(
    'a Send during initialization waits for and reuses the text engine',
    () async {
      final backend = _TextEngineBackend()..creationGate = Completer<void>();
      final (port, assets) = await createPort(backend);
      final load = port.loadModel(
        assets: assets,
        settings: _settings,
        isWeb: false,
      );
      await backend.creationStarted.future;
      final loading = port.runtimeStore.state;
      final readyWhilePreparing = port.isEngineReady;
      final sent = port.streamTurn(greeting('')).toList();
      await Future<void>.delayed(Duration.zero);
      final runsWhilePreparing = backend.runs;
      backend.creationGate!.complete();
      await load;
      final events = await sent;

      expect(loading.phase, StudioEnginePhase.loading);
      expect(loading.statusMessage, contains('LiteRT-LM text engine'));
      expect(readyWhilePreparing, isFalse);
      expect(runsWhilePreparing, 0);
      expect(events.whereType<StudioTurnCompletedEvent>(), hasLength(1));
      expect(backend.creations, 1);
    },
  );

  test(
    'cancelling a Send waiting for initialization keeps the prepared engine',
    () async {
      final backend = _TextEngineBackend()..creationGate = Completer<void>();
      final (port, assets) = await createPort(backend);
      final load = port.loadModel(
        assets: assets,
        settings: _settings,
        isWeb: false,
      );
      await backend.creationStarted.future;
      final sent = port.streamTurn(greeting('')).toList();
      await Future<void>.delayed(Duration.zero);
      final cancelsBefore = backend.cancels;
      port.cancelGeneration();
      final cancelsWhilePreparing = backend.cancels - cancelsBefore;
      backend.creationGate!.complete();
      await load;
      final events = await sent;

      expect(cancelsWhilePreparing, 0);
      expect(events, isEmpty);
      expect(backend.runs, 0);
      await port.streamTurn(greeting('')).drain<void>();
      expect(backend.creations, 1);
    },
  );

  for (final action in ['unload', 'switch', 'dispose']) {
    test(
      '$action during LiteRT-LM initialization waits for native settlement',
      () async {
        final backend = _TextEngineBackend()..creationGate = Completer<void>();
        final (port, assets) = await createPort(backend);
        final phases = <StudioEnginePhase>[];
        final subscription = port.runtimeStore.stream.listen(
          (snapshot) => phases.add(snapshot.phase),
        );
        addTearDown(subscription.cancel);
        final initialLoad = expectLater(
          port.loadModel(assets: assets, settings: _settings, isWeb: false),
          throwsA(isA<LlamaException>()),
        );
        await backend.creationStarted.future;
        final finish = switch (action) {
          'unload' => port.unloadModel(),
          'switch' => port.loadModel(
            assets: assets,
            settings: _settings.copyWith(contextSize: 2048),
            isWeb: false,
          ),
          _ => port.dispose(),
        };
        await Future<void>.delayed(Duration.zero);
        final readyWhilePreparing = port.isEngineReady;
        final freesWhilePreparing = backend.frees;
        if (action == 'switch') backend.failCreation = true;
        backend.creationGate!.complete();
        await initialLoad;
        await finish;
        await Future<void>.delayed(Duration.zero);

        expect(readyWhilePreparing, isFalse);
        expect(freesWhilePreparing, 0);
        if (action == 'switch') {
          expect(backend.creations, 2);
          expect(backend.loadedContext, 2048);
          expect(
            phases.where((phase) => phase == StudioEnginePhase.ready),
            hasLength(1),
          );
        } else {
          expect(phases, isNot(contains(StudioEnginePhase.ready)));
        }
        expect(phases, isNot(contains(StudioEnginePhase.error)));
        expect(backend.frees, 1);
      },
    );
  }

  for (final skip in ['GGUF', 'web', 'remote']) {
    test('$skip load skips native text engine preparation', () async {
      final backend = _TextEngineBackend(
        runtime: skip == 'GGUF' ? LlamaRuntime.llamaCpp : LlamaRuntime.liteRtLm,
        supportsUrlLoading: skip != 'GGUF',
      );
      final (port, local) = await createPort(backend);
      final assets = skip == 'GGUF'
          ? local
          : ResolvedModelAssets(
              descriptor: local.descriptor,
              primarySource: ModelSource.url(
                Uri.parse('https://example.test/model.litertlm'),
              ),
            );
      await port.loadModel(
        assets: assets,
        settings: _settings,
        isWeb: skip == 'web',
      );
      expect(port.isEngineReady, isTrue);
      expect(backend.creations, 0);
    });
  }

  test(
    'the first turn after warmup reuses the whole prepared prefix',
    () async {
      final backend = _PrefixBackend();
      final (port, assets) = await createPort(backend);
      await port.loadModel(assets: assets, settings: _settings, isWeb: false);
      expect(port, isA<StudioChatPrefixPreparation>());
      (port as StudioChatPrefixPreparation).prepareChatPrefix('System. Skill.');
      await backend.started.future;
      await Future<void>.delayed(Duration.zero);
      await port.streamTurn(greeting('System. Skill.')).drain<void>();
      expect(backend.cachedTokens, backend.preparedPrompt!.length);
      expect(backend.cachedTokens, greaterThan('System. Skill.'.length));
    },
  );

  test('Send cancels and drains in-flight warmup before generating', () async {
    final backend = _PrefixBackend(hold: true);
    final (port, assets) = await createPort(backend);
    await port.loadModel(assets: assets, settings: _settings, isWeb: false);
    expect(port, isA<StudioChatPrefixPreparation>());
    (port as StudioChatPrefixPreparation).prepareChatPrefix('System.');
    await backend.started.future;
    expect(port.runtimeStore.state.isReady, isTrue);
    final events = await port.streamTurn(greeting('System.')).toList();
    expect(events.whereType<StudioTurnCompletedEvent>(), hasLength(1));
    expect(backend.cancelled, isTrue);
    expect(backend.cachedTokens, 0);
  });

  for (final backend in [
    _PrefixBackend(runtime: LlamaRuntime.liteRtLm),
    _PrefixBackend(modelArchitecture: 'qwen35'),
  ]) {
    test(
      '${backend.runtime}/${backend.modelArchitecture} skips preparation',
      () async {
        final (port, assets) = await createPort(backend);
        await port.loadModel(assets: assets, settings: _settings, isWeb: false);
        expect(port.supportsChatPrefixPreparation, isFalse);
        port.prepareChatPrefix('System.');
        await Future<void>.delayed(Duration.zero);
        expect(backend.started.isCompleted, isFalse);
        await port.streamTurn(greeting('System.')).drain<void>();
        expect(backend.cachedTokens, 0);
      },
    );
  }

  test('explicit load prepares and refreshes the active Chat prefix', () async {
    final backend = _PrefixBackend();
    final (port, assets) = await createPort(backend);
    final (hub, chat, shell, skills) = await _prefixWorkspace(port);
    final path = assets.descriptor.sourceUri;

    await hub.activateChatModel(assets.descriptor);
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparedPrompt, isNull);
    await hub.loadCustomModel(pathOrUrl: path);
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparedPrompt, contains('dart-flutter-engineer'));

    await chat.updateActivePromptConfig(systemPrompt: 'Custom instructions.');
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparedPrompt, contains('Custom instructions.'));
    await skills.setSkillEnabled('builtin:dart-flutter-engineer', false);
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparedPrompt, isNot(contains('dart-flutter-engineer')));

    final beforeContextChange = backend.preparations;
    await shell.updateSettings((s) => s.copyWith(contextSize: 8192));
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparations, beforeContextChange + 1);
    await shell.updateSettings(
      (s) => s.copyWith(speculativeMode: StudioSpeculativeMode.ngramSimple),
    );
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparations, beforeContextChange + 1);
    await shell.updateSettings(
      (s) => s.copyWith(speculativeMode: StudioSpeculativeMode.off),
    );
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparations, beforeContextChange + 2);

    chat.addPendingAttachment(
      const StudioAttachment(
        id: 'image',
        kind: StudioAttachmentKind.image,
        name: 'image.png',
      ),
    );
    await chat.updateActivePromptConfig(
      systemPrompt: 'Instructions after attaching.',
    );
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparations, beforeContextChange + 2);
    chat.removePendingAttachment('image');
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparations, beforeContextChange + 3);

    final nextModel = await File('$path.next.gguf').writeAsString('GGUF');
    await hub.loadCustomModel(pathOrUrl: nextModel.path);
    await Future<void>.delayed(Duration.zero);
    expect(backend.preparations, beforeContextChange + 4);
    expect(backend.preparedPrompt, contains('Instructions after attaching.'));
    await chat.sendMessage('Hello!');
    expect(backend.cachedTokens, backend.preparedPrompt!.length);
  });

  final gemmaPath = Platform.environment['STUDIO_PREFIX_GEMMA_GGUF'];
  test(
    'Gemma 4 first Chat turn reuses the prefix with matching greedy text',
    () async {
      const prompt = 'Write 100 words about a lighthouse in a storm.';
      Future<({int evaluated, String text})> turn({required bool warm}) async {
        final port = DirectLlamaInferencePort();
        addTearDown(port.dispose);
        final (hub, chat, shell, _) = await _prefixWorkspace(port);
        await shell.updateSettings(
          (s) => s.copyWith(
            computeDevice: ComputeDevice.cpu,
            preferredBackend: GpuBackend.cpu,
            gpuLayers: 0,
            contextSize: 8192,
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
            temperature: 0,
            maxTokens: 16,
          ),
        );
        if (warm) {
          await hub.loadCustomModel(pathOrUrl: gemmaPath!);
          expect(port.runtimeStore.state.isReady, isTrue);
          expect(port.supportsChatPrefixPreparation, isTrue);
          final deadline = DateTime.now().add(const Duration(seconds: 20));
          int? preparedTokens;
          while (DateTime.now().isBefore(deadline)) {
            final perf = await port.engine.getPerformanceContext();
            if (perf != null && perf.promptEvalTokens >= 240) {
              preparedTokens = perf.promptEvalTokens;
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          expect(preparedTokens, 245);
        } else {
          await port.loadCustomSource(
            descriptor: StudioModelDescriptor(
              id: 'gemma',
              name: 'Gemma 4 E2B it',
              description: 'Local prompt reuse fixture',
              filename: 'gemma.gguf',
              sourceUri: gemmaPath!,
              category: StudioModelCategory.chat,
            ),
            settings: shell.currentSettings,
            isWeb: false,
          );
        }
        await chat.sendMessage(prompt);
        final message = chat.state.activeConversation!.activeBranch.last;
        final perf = port.runtimeStore.state.perfContext!;
        expect(message.isError, isFalse);
        await port.unloadModel();
        return (evaluated: perf.promptEvalTokens, text: message.text);
      }

      final cold = await turn(warm: false);
      final warm = await turn(warm: true);
      print(
        'First-turn prompt tokens evaluated: cold=${cold.evaluated}, warm=${warm.evaluated}',
      );
      expect(cold.evaluated, 263);
      expect(warm.evaluated, inInclusiveRange(1, 23));
      expect(warm.text, cold.text);
    },
    skip: gemmaPath == null ? 'Set STUDIO_PREFIX_GEMMA_GGUF.' : false,
    tags: 'local-only',
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('clears the previous report at the start of a failing reload', () async {
    final backend = _LoadReportingBackend();
    final (port, assets) = await createPort(backend);
    await port.loadModel(assets: assets, settings: _settings, isWeb: false);
    expect(port.runtimeStore.state.loadReport, isNotNull);
    final loading = port.runtimeStore.stream.firstWhere(
      (snapshot) => snapshot.phase == StudioEnginePhase.loading,
    );
    backend.failLoad = true;
    await expectLater(
      port.loadModel(assets: assets, settings: _settings, isWeb: false),
      throwsA(isA<LlamaException>()),
    );
    expect((await loading).loadReport, isNull);
    expect(port.runtimeStore.state.phase, StudioEnginePhase.error);
    expect(port.runtimeStore.state.loadReport, isNull);
  });

  test(
    'unload clears the report and Auto-Tune if the engine is already unloaded',
    () async {
      final (port, assets) = await createPort(_LoadReportingBackend());
      await port.loadModel(
        assets: assets,
        settings: _settings,
        isWeb: false,
        autoTunedFromContextSize: 8192,
      );
      await port.engine.unloadModel();
      expect(port.isEngineReady, isFalse);
      expect(port.runtimeStore.state.loadReport, isNotNull);
      expect(port.runtimeStore.state.autoTunedFromContextSize, 8192);

      await port.unloadModel();

      expect(port.runtimeStore.state.phase, StudioEnginePhase.unloaded);
      expect(port.runtimeStore.state.loadReport, isNull);
      expect(port.runtimeStore.state.autoTunedFromContextSize, isNull);
    },
  );

  test(
    'post-turn probe cannot publish a report to a non-ready snapshot',
    () async {
      final backend = _LoadReportingBackend();
      await runTurn(
        backend,
        beforeTurn: (port) {
          backend.onPostTurnProbe = () {
            // Studio lifecycle operations drain the turn before publishing a
            // new phase. Inject the interleaving at the report-probe boundary.
            final store =
                port.runtimeStore as StateStore<StudioRuntimeSnapshot>;
            store.set(
              const StudioRuntimeSnapshot(phase: StudioEnginePhase.unloaded),
            );
          };
        },
        onCompleted: (snapshot) {
          expect(snapshot.isReady, isFalse);
          expect(snapshot.loadReport, isNull);
        },
      );
      expect(backend.probes, 2);
    },
  );

  for (final fail in [false, true]) {
    test(
      'refreshes the load report after an exclusive generation (error: $fail)',
      () async {
        final backend = _LoadReportingBackend()..failGeneration = fail;
        final (port, assets) = await createPort(backend);
        await port.loadModel(assets: assets, settings: _settings, isWeb: false);
        expect(port.runtimeStore.state.loadReport?.isProvisional, isTrue);

        final result = port.runExclusiveOnEngine(
          'Playground throughput benchmark',
          (engine) => engine.generate('Hello!').join(),
        );
        if (fail) {
          await expectLater(result, throwsA(isA<LlamaException>()));
        } else {
          expect(await result, _answer.join());
        }

        expect(port.runtimeStore.state.loadReport?.isProvisional, isFalse);
        expect(port.runtimeStore.state.loadReport?.device, ComputeDevice.cpu);
        expect(port.isBusy, isFalse);
      },
    );
  }

  test('refreshes the load report when a chat generation throws', () async {
    final backend = _LoadReportingBackend()..failGeneration = true;
    final (port, assets) = await createPort(backend);
    await port.loadModel(assets: assets, settings: _settings, isWeb: false);
    expect(port.runtimeStore.state.loadReport?.isProvisional, isTrue);

    await expectLater(
      port.streamTurn(greeting('')),
      emitsInOrder([emitsError(isA<LlamaException>()), emitsDone]),
    );

    expect(port.runtimeStore.state.loadReport?.isProvisional, isFalse);
    expect(port.runtimeStore.state.loadReport?.device, ComputeDevice.cpu);
    expect(port.isBusy, isFalse);
  });

  test(
    'refreshes the provisional load report when the first turn settles',
    () async {
      await runTurn(
        _LoadReportingBackend(),
        onLoaded: (snapshot) {
          expect(snapshot.loadReport?.isProvisional, isTrue);
          expect(snapshot.loadReport?.device, ComputeDevice.gpu);
        },
        onCompleted: (snapshot) {
          expect(snapshot.loadReport?.isProvisional, isFalse);
          expect(snapshot.loadReport?.device, ComputeDevice.cpu);
          expect(
            snapshot.loadReport?.adjustments.single.kind,
            LlamaLoadAdjustmentKind.gpuEngineFallback,
          );
        },
      );
    },
  );

  test(
    'a failed load-report probe leaves load and generation usable',
    () async {
      final backend = _LoadReportingBackend(failProbe: true);
      final events = await runTurn(
        backend,
        onLoaded: (snapshot) {
          expect(snapshot.isReady, isTrue);
          expect(snapshot.loadReport, isNull);
        },
        onCompleted: (snapshot) => expect(snapshot.loadReport, isNull),
      );
      expect(events.whereType<StudioTurnCompletedEvent>(), hasLength(1));
      expect(backend.probes, 2);
    },
  );

  test(
    'LiteRT-LM uses evaluated tokens and decode time without usage',
    () async {
      final events = await runTurn(_MetricsBackend());
      expect(events.whereType<StudioTextDeltaEvent>(), hasLength(2));
      final metrics = _metrics(events);
      expect(metrics.generatedTokens, 24);
      expect(metrics.decodeElapsedMs, 800);
      expect(metrics.tokensPerSecond, 30);
    },
  );

  test(
    'reported generation usage takes precedence over LiteRT-LM perf',
    () async {
      final events = await runTurn(
        _MetricsBackend(
          usage: const LlamaGenerationUsage(
            promptTokens: 9,
            completionTokens: 7,
          ),
        ),
      );
      final metrics = _metrics(events);
      expect(metrics.promptTokens, 9);
      expect(metrics.generatedTokens, 7);
      expect(metrics.decodeElapsedMs, inInclusiveRange(1, metrics.elapsedMs));
    },
  );

  test('llama.cpp keeps chunk counts and wall-clock decode time', () async {
    final events = await runTurn(
      _MetricsBackend(runtime: LlamaRuntime.llamaCpp),
    );
    _expectChunkMetrics(events, 2);
  });

  for (final evalMs in <double?>[null, 0]) {
    test(
      'LiteRT-LM keeps chunk metrics with ${evalMs == null ? 'missing' : 'zero'} decode time',
      () async {
        final events = await runTurn(_MetricsBackend(evalMs: evalMs));
        _expectChunkMetrics(events, 2);
      },
    );
  }

  test('LiteRT-LM keeps chunk metrics across tool rounds', () async {
    final backend = _MetricsBackend(
      outputs: [
        ['Inspecting files. ', '<|tool_call>call:read{}<tool_call|>'],
        _answer,
      ],
    );
    final events = await runTurn(
      backend,
      tool: ToolDefinition(
        name: 'read',
        description: 'Reads a fixture',
        parameters: const [],
        handler: (_) async => 'fixture',
      ),
    );
    expect(backend.runs, 2);
    expect(events.whereType<StudioToolInvocationEvent>(), hasLength(2));
    _expectChunkMetrics(events, 4);
  });

  test('LiteRT-LM keeps chunk metrics across reasoning recovery', () async {
    final backend = _MetricsBackend(
      outputs: [
        ['<|channel>thought\nConsidering the answer.<channel|>'],
        _answer,
      ],
    );
    final events = await runTurn(
      backend,
      settings: _settings.copyWith(thinkingEnabled: true),
    );
    expect(backend.runs, 2);
    expect(events.whereType<StudioThinkingDeltaEvent>(), hasLength(1));
    _expectChunkMetrics(events, 3);
  });
}

class _LoadReportingBackend extends _MetricsBackend
    implements BackendLoadReporting {
  _LoadReportingBackend({this.failProbe = false}) : super(evalMs: null);

  final bool failProbe;
  int probes = 0;
  bool failLoad = false;
  bool failGeneration = false;
  void Function()? onPostTurnProbe;

  @override
  Future<int> modelLoad(String path, ModelParams params) {
    if (failLoad) throw StateError('Scripted model load failure');
    return super.modelLoad(path, params);
  }

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) async* {
    if (failGeneration) {
      runs++;
      throw LlamaInferenceException('Scripted generation failure');
    }
    yield* super.generate(contextHandle, prompt, params, parts: parts);
  }

  @override
  Future<LlamaLoadReport?> getLoadReport(int contextHandle) async {
    probes++;
    if (failProbe) throw StateError('Load-report probe unavailable');
    final provisional = runs == 0;
    if (!provisional) onPostTurnProbe?.call();
    return LlamaLoadReport(
      runtime: runtime,
      requestedDevice: ComputeDevice.auto,
      device: provisional ? ComputeDevice.gpu : ComputeDevice.cpu,
      backendName: provisional ? 'GPU' : 'CPU',
      gpuLayers: provisional ? ModelParams.maxGpuLayers : 0,
      contextSize: 4096,
      threads: provisional ? null : 4,
      threadsBatch: null,
      isProvisional: provisional,
      adjustments: [
        if (!provisional)
          const LlamaLoadAdjustment(
            kind: LlamaLoadAdjustmentKind.gpuEngineFallback,
            message: 'GPU initialization failed. The CPU retry succeeded.',
          ),
      ],
    );
  }
}

StudioTurnMetrics _metrics(List<StudioTurnEvent> events) =>
    events.whereType<StudioTurnCompletedEvent>().single.result.metrics;

void _expectChunkMetrics(List<StudioTurnEvent> events, int expectedCount) {
  final metrics = _metrics(events);
  expect(metrics.generatedTokens, expectedCount);
  expect(metrics.decodeElapsedMs, inInclusiveRange(1, metrics.elapsedMs));
}

class _PrefixBackend extends _MetricsBackend {
  _PrefixBackend({
    super.runtime = LlamaRuntime.llamaCpp,
    this.hold = false,
    this.modelArchitecture = 'gemma4',
  });

  final bool hold;
  final String modelArchitecture;
  final started = Completer<void>();
  bool cancelled = false;
  String? preparedPrompt;
  int cachedTokens = 0;
  int preparations = 0;

  @override
  Future<int> modelLoad(String path, ModelParams params) {
    preparedPrompt = null;
    return super.modelLoad(path, params);
  }

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async => {
    'general.architecture': modelArchitecture,
    'tokenizer.chat_template':
        '{% for message in messages %}<|turn>{{ message.role }}\n{{ message.content }}<turn|>\n{% endfor %}'
        '{% if add_generation_prompt %}<|turn>model\n{% endif %}',
  };

  @override
  Future<List<int>> tokenize(
    int modelHandle,
    String text, {
    bool addSpecial = true,
  }) async => text.codeUnits;

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) {
    if (params.maxTokens != 0) {
      if (hold) expect(cancelled, isTrue);
      final prefix = preparedPrompt;
      if (params.reusePromptPrefix &&
          prefix != null &&
          prompt.startsWith(prefix)) {
        cachedTokens = prefix.length;
      }
      return Stream.value(utf8.encode('Hello.'));
    }
    if (!hold) {
      preparedPrompt = prompt;
      preparations++;
      if (!started.isCompleted) started.complete();
      return const Stream.empty();
    }
    late final StreamController<List<int>> controller;
    controller = StreamController<List<int>>(
      onListen: started.complete,
      onCancel: () async {
        await Future<void>.delayed(Duration.zero);
        cancelled = true;
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }
}

Future<
  (
    ModelHubController,
    ChatWorkspaceController,
    StudioShellController,
    SkillRegistry,
  )
>
_prefixWorkspace(DirectLlamaInferencePort port) async {
  final kv = InMemoryKeyValueStore();
  final shell = StudioShellController(keyValueStore: kv);
  final skills = SkillRegistry(keyValueStore: kv);
  final storage = FakeStudioStoragePort();
  final chat = ChatWorkspaceController(
    conversationStore: KeyValueConversationStore(kv),
    inferencePort: port,
    shellController: shell,
    skillRegistry: skills,
    settingsUpdates: shell.store.select((state) => state.settings),
  );
  final hub = ModelHubController(
    deps: StudioStorageAndInferenceDeps(
      storagePort: storage,
      inferencePort: port,
      shellController: shell,
    ),
    isWeb: false,
    isMobile: false,
    onExplicitChatModelLoaded: chat.prepareChatPrefixAfterLoad,
  );
  addTearDown(() async {
    await hub.dispose();
    await chat.dispose();
    await shell.dispose();
    await skills.dispose();
    await storage.dispose();
  });
  await shell.initialize();
  await shell.updateSettings(
    (s) => s.copyWith(
      thinkingEnabled: false,
      toolsEnabled: false,
      autoTuneHardware: false,
    ),
  );
  await skills.initialize();
  await chat.initialize();
  return (hub, chat, shell, skills);
}

class _TextEngineBackend extends _MetricsBackend
    implements
        BackendTextChatPreparation,
        BackendGenerationCapabilitiesSupport {
  _TextEngineBackend({
    super.runtime,
    this.supportsUrlLoading = false,
    this.supportsPenalties = false,
  });

  @override
  final bool supportsUrlLoading;
  final bool supportsPenalties;
  bool failCreation = false;
  int creations = 0;
  int frees = 0;
  int cancels = 0;
  int? loadedContext;
  bool? activeSpeculation;
  final creationStarted = Completer<void>();
  Completer<void>? creationGate;

  @override
  Future<int> modelLoad(String path, ModelParams params) {
    loadedContext = params.contextSize;
    return super.modelLoad(path, params);
  }

  @override
  Future<void> contextFree(int contextHandle) async {
    frees++;
    activeSpeculation = null;
    await super.contextFree(contextHandle);
  }

  @override
  void cancelGeneration() {
    cancels++;
    super.cancelGeneration();
  }

  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      BackendGenerationCapabilities(
        minP: false,
        penalty: supportsPenalties,
        presencePenalty: supportsPenalties,
        thinkingBudget: false,
        speculativeDecodingStrategies: {SpeculativeDecodingStrategy.mtp},
      );

  @override
  Future<void> prepareTextChat(
    int contextHandle, {
    required bool speculativeDecoding,
  }) async {
    if (activeSpeculation == speculativeDecoding) return;
    creations++;
    final gate = creationGate;
    if (!creationStarted.isCompleted) creationStarted.complete();
    if (gate != null) await gate.future;
    if (failCreation) {
      failCreation = false;
      throw LlamaModelException('Native creation failed.');
    }
    activeSpeculation = speculativeDecoding;
  }

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) async* {
    await prepareTextChat(
      contextHandle,
      speculativeDecoding: params.isSpeculativeDecodingEnabled,
    );
    yield* super.generate(contextHandle, prompt, params, parts: parts);
  }
}

class _MetricsBackend extends FakeSpeculativeFallbackBackend
    implements
        BackendRuntimeIdentity,
        BackendPerformanceDiagnostics,
        BackendGenerationUsageReporting {
  _MetricsBackend({
    this.runtime = LlamaRuntime.liteRtLm,
    this.usage,
    this.outputs = const [_answer],
    this.evalMs = 800,
  });

  @override
  final LlamaRuntime runtime;
  final LlamaGenerationUsage? usage;
  final List<List<String>> outputs;
  final double? evalMs;
  int runs = 0;

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async => {
    'general.architecture': 'gemma4',
    'tokenizer.chat_template':
        '<|turn>user\n{{ messages[0]["content"] }}<turn|>{% if add_generation_prompt %}<|turn>model\n{% endif %}',
  };

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) async* {
    for (final batch in outputs[runs++]) {
      yield utf8.encode(batch);
    }
  }

  @override
  Future<BackendPerfContextData?> getPerformanceContext(
    int contextHandle,
  ) async {
    final duration = evalMs;
    if (runs == 0 || duration == null) return null;
    return BackendPerfContextData(
      loadMs: 0,
      promptEvalMs: 100,
      evalMs: duration,
      sampleMs: 0,
      promptEvalTokens: 11,
      evalTokens: 24,
      sampleCount: 24,
      reusedGraphs: 0,
    );
  }

  @override
  LlamaGenerationUsage? generationUsageOf(Stream<List<int>> generation) =>
      usage;
}
