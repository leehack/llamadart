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
    List<StudioAttachment> attachments = const [],
    String? jsonSchema,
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
                attachments: attachments,
              ),
            ],
            settings: settings,
            jsonSchema: jsonSchema,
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

  group('speculative fallback prefix preparation', () {
    final mtpFailure = LlamaSpeculativeDecodingUnsupportedException(
      'Speculative session setup failed.',
      strategies: [SpeculativeDecodingStrategy.mtp],
    );

    Future<
      (_PrefixBackend, ModelHubController, ChatWorkspaceController, String)
    >
    mtpWorkspace(
      LlamaUnsupportedException? failure, {
      StudioConversationStore? conversationStore,
    }) async {
      final backend = _PrefixBackend()..speculativeFailure = failure;
      final (port, assets) = await createPort(backend);
      final (hub, chat, shell, _) = await _prefixWorkspace(
        port,
        conversationStore: conversationStore,
      );
      await shell.updateSettings(
        (s) => s.copyWith(speculativeMode: StudioSpeculativeMode.mtp),
      );
      await hub.loadCustomModel(pathOrUrl: assets.descriptor.sourceUri);
      await Future<void>.delayed(Duration.zero);
      return (backend, hub, chat, assets.descriptor.sourceUri);
    }

    test('skips preparation under MTP until the plain fallback', () async {
      final (backend, hub, chat, path) = await mtpWorkspace(mtpFailure);
      expect(backend.preparations, 0);

      await chat.sendMessage('Hello!');
      expect(backend.recordedSpeculativeFlags, <bool>[true, false]);
      final firstReply = chat.state.activeConversation!.activeBranch.last;
      expect(firstReply.speculativeFallbackNotice, contains('plain decoding'));
      await Future<void>.delayed(Duration.zero);
      expect(backend.preparations, 0);

      await chat.createConversation();
      await backend.started.future.timeout(const Duration(seconds: 2));
      expect(backend.preparations, 1);
      await chat.sendMessage('Again.');
      expect(backend.recordedSpeculativeFlags, <bool>[true, false, false]);
      expect(backend.cachedTokens, backend.preparedPrompt!.length);
      final nextReply = chat.state.activeConversation!.activeBranch.last;
      expect(
        nextReply.speculativeFallbackNotice,
        firstReply.speculativeFallbackNotice,
      );

      backend.speculativeFailure = null;
      await hub.loadCustomModel(pathOrUrl: path);
      await chat.createConversation();
      await Future<void>.delayed(Duration.zero);
      expect(backend.preparations, 1);
      expect(backend.preparedPrompt, isNull);
      await chat.sendMessage('After reload.');
      expect(backend.recordedSpeculativeFlags, <bool>[
        true,
        false,
        false,
        true,
      ]);
      final reloadedReply = chat.state.activeConversation!.activeBranch.last;
      expect(reloadedReply.speculativeFallbackNotice, isNull);
    });

    test('rearms prefill only after a warm Send completes', () async {
      final store = _GatedConversationStore();
      final (backend, _, chat, _) = await mtpWorkspace(
        mtpFailure,
        conversationStore: store,
      );
      await chat.sendMessage('Hello!');
      expect(backend.preparations, 0);

      await chat.createConversation();
      await backend.started.future.timeout(const Duration(seconds: 2));
      expect(backend.preparations, 1);

      store.delayNextSave = true;
      final send = chat.sendMessage('Again.');
      final int whileSubmitting;
      try {
        await store.saveEntered.future.timeout(const Duration(seconds: 2));
        expect(chat.state.isSubmitting, isTrue);
        expect(chat.state.activeConversation!.activeBranch, isEmpty);
        await Future<void>.delayed(Duration.zero);
        whileSubmitting = backend.preparations;
      } finally {
        store.releaseSave.complete();
        await send;
      }

      final afterSend = backend.preparations;
      await chat.createConversation();
      await Future<void>.delayed(Duration.zero);
      expect(
        (
          whileSubmitting: whileSubmitting,
          afterSend: afterSend,
          inNextChat: backend.preparations - afterSend,
        ),
        (whileSubmitting: 1, afterSend: 1, inNextChat: 1),
      );
    });

    test('does not prepare while MTP decoding works', () async {
      final (backend, _, chat, _) = await mtpWorkspace(null);
      await chat.sendMessage('Hello!');
      await Future<void>.delayed(Duration.zero);
      expect(backend.recordedSpeculativeFlags, <bool>[true]);
      await chat.createConversation();
      await Future<void>.delayed(Duration.zero);
      expect(backend.preparations, 0);
    });

    test(
      'does not prepare after a non-speculative unsupported error',
      () async {
        final (backend, _, chat, _) = await mtpWorkspace(
          LlamaUnsupportedException('This native build lacks the API.'),
        );
        await chat.sendMessage('Hello!');
        await chat.createConversation();
        await Future<void>.delayed(Duration.zero);
        expect(backend.preparations, 0);
      },
    );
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

  test(
    'Gemma 4 keeps the prewarmed prefix after an MTP fallback',
    () async {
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
          speculativeMode: StudioSpeculativeMode.mtp,
        ),
      );
      await hub.loadCustomModel(pathOrUrl: gemmaPath!);
      expect(port.runtimeStore.state.isReady, isTrue);

      await chat.sendMessage('Write 100 words about a lighthouse in a storm.');
      final firstReply = chat.state.activeConversation!.activeBranch.last;
      expect(firstReply.isError, isFalse);
      expect(firstReply.speculativeFallbackNotice, contains('plain decoding'));
      expect(port.speculativeFallbackActive, isTrue);

      final firstTurnTokens =
          port.runtimeStore.state.perfContext!.promptEvalTokens;
      await chat.createConversation();
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      var preparedTokens = firstTurnTokens;
      while (DateTime.now().isBefore(deadline) &&
          preparedTokens == firstTurnTokens) {
        final perf = await port.engine.getPerformanceContext();
        preparedTokens = perf?.promptEvalTokens ?? firstTurnTokens;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(preparedTokens, 245);

      await chat.sendMessage('Write 100 words about a lighthouse in a storm.');
      final message = chat.state.activeConversation!.activeBranch.last;
      final evaluated = port.runtimeStore.state.perfContext!.promptEvalTokens;
      print('Post-fallback next turn prompt tokens evaluated: $evaluated');
      expect(message.isError, isFalse);
      expect(
        message.speculativeFallbackNotice,
        firstReply.speculativeFallbackNotice,
      );
      expect(evaluated, inInclusiveRange(1, 23));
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
    'completed turns retain the latest LiteRT placement through reload',
    () async {
      final backend = _LoadReportingBackend()
        ..npuTurn = LiteRtLmNpuTurnPlacement.none;
      final (port, assets) = await createPort(backend);
      await port.loadModel(assets: assets, settings: _settings, isWeb: false);

      final metrics = <StudioTurnMetrics>[];
      for (final turn in [
        LiteRtLmNpuTurnPlacement.participated,
        LiteRtLmNpuTurnPlacement.pending,
        LiteRtLmNpuTurnPlacement.none,
        LiteRtLmNpuTurnPlacement.cpuFallback,
      ]) {
        backend.npuTurn = turn;
        final result = _metrics(await port.streamTurn(greeting('')).toList());
        metrics.add(result);
        expect(result.requestedComputeDevice, ComputeDevice.npu);
        expect(result.appliedComputeDevice, ComputeDevice.npu);
        expect(
          result.npuPlacementSummary?.compatibility,
          LiteRtLmNpuCompatibility.compatible,
        );
        expect(
          result.npuPlacementSummary?.engine,
          LiteRtLmNpuEnginePlacement.admitted,
        );
        expect(result.npuPlacementSummary?.turn, turn);
      }

      backend.npuTurn = LiteRtLmNpuTurnPlacement.participated;
      final stopped = await port.streamTurn(greeting('')).map((event) {
        if (event is StudioTextDeltaEvent) port.cancelGeneration();
        return event;
      }).toList();
      final stoppedResult = stopped
          .whereType<StudioTurnCompletedEvent>()
          .single
          .result;
      expect(stoppedResult.transcript, isEmpty);
      expect(stoppedResult.metrics.npuPlacementSummary, isNull);

      backend.npuTurn = null;
      await port.loadModel(
        assets: assets,
        settings: _settings.copyWith(computeDevice: ComputeDevice.cpu),
        isWeb: false,
      );
      final cpu = _metrics(await port.streamTurn(greeting('')).toList());
      expect(cpu.requestedComputeDevice, ComputeDevice.cpu);
      expect(cpu.appliedComputeDevice, ComputeDevice.cpu);
      expect(cpu.npuPlacementSummary, isNull);
      expect(backend.probes, 8);

      final now = DateTime.utc(2026);
      final conversation = StudioConversation.create(id: 'placement', now: now)
          .appendChild(
            parentId: null,
            message: StudioMessage(
              id: 'assistant',
              role: StudioRole.assistant,
              text: _answer.join(),
              metrics: metrics.first,
              createdAt: now,
            ),
          );
      const codec = StudioConversationCodec();
      final restored = codec
          .decodeJson(codec.encodeJson(conversation))
          .nodes
          .single
          .metrics!;
      expect(restored.requestedComputeDevice, ComputeDevice.npu);
      expect(restored.appliedComputeDevice, ComputeDevice.npu);
      expect(
        restored.npuPlacementSummary?.compatibility,
        LiteRtLmNpuCompatibility.compatible,
      );
      expect(
        restored.npuPlacementSummary?.engine,
        LiteRtLmNpuEnginePlacement.admitted,
      );
      expect(
        restored.npuPlacementSummary?.turn,
        LiteRtLmNpuTurnPlacement.participated,
      );

      final legacy = StudioTurnMetrics.fromJson(const {
        'generatedTokens': 2,
        'elapsedMs': 100,
        'decodeElapsedMs': 25,
      });
      expect(legacy.requestedComputeDevice, isNull);
      expect(legacy.appliedComputeDevice, isNull);
      expect(legacy.npuPlacementSummary, isNull);
      expect(legacy.generatedTokens, 2);
    },
  );

  test('unknown serialized turn placement decodes to none', () {
    final metrics = StudioTurnMetrics.fromJson(const {
      'npuPlacementSummary': {
        'compatibility': 'compatible',
        'engine': 'admitted',
        'turn': 'futurePlacement',
      },
    });

    expect(metrics.npuPlacementSummary?.turn, LiteRtLmNpuTurnPlacement.none);
  });

  for (final pausePerf in [true, false]) {
    test(
      'Stop during ${pausePerf ? 'performance' : 'load-report'} diagnostics keeps the completed turn',
      () async {
        final backend = _LoadReportingBackend(evalMs: 800)
          ..npuTurn = LiteRtLmNpuTurnPlacement.participated;
        final (port, assets) = await createPort(backend);
        await port.loadModel(assets: assets, settings: _settings, isWeb: false);
        final entered = Completer<void>();
        final release = Completer<void>();
        Future<void> pauseDiagnostics() {
          entered.complete();
          return release.future;
        }

        if (pausePerf) {
          backend.onPostTurnPerf = pauseDiagnostics;
        } else {
          backend.onPostTurnProbe = pauseDiagnostics;
        }

        final events = port.streamTurn(greeting('')).toList();
        try {
          await entered.future.timeout(const Duration(seconds: 5));
          port.cancelGeneration();
        } finally {
          release.complete();
        }

        final result = (await events)
            .whereType<StudioTurnCompletedEvent>()
            .single
            .result;
        expect(result.text, _answer.join());
        expect(result.transcript, hasLength(1));
        expect(result.transcript.single.role, StudioRole.assistant);
        expect(result.transcript.single.text, _answer.join());
        expect(
          result.metrics.npuPlacementSummary?.turn,
          LiteRtLmNpuTurnPlacement.participated,
        );
        expect(result.metrics.hasRuntimeTokenCount, isTrue);
      },
    );
  }

  test(
    'refreshes the provisional load report when the first turn settles',
    () async {
      final events = await runTurn(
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
      final metrics = _metrics(events);
      expect(metrics.requestedComputeDevice, ComputeDevice.auto);
      expect(metrics.appliedComputeDevice, ComputeDevice.cpu);
      expect(metrics.npuPlacementSummary, isNull);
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
      expect(metrics.hasRuntimeTokenCount, isTrue);
      expect(
        StudioTurnMetrics.fromJson(metrics.toJson()).hasRuntimeTokenCount,
        isTrue,
      );
      final legacyJson = metrics.toJson()..remove('hasRuntimeTokenCount');
      expect(
        StudioTurnMetrics.fromJson(legacyJson).hasRuntimeTokenCount,
        isFalse,
      );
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
      expect(metrics.hasRuntimeTokenCount, isTrue);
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

  test('LiteRT-LM persists final placement across tool rounds', () async {
    final backend = _LoadReportingBackend(
      evalMs: 800,
      outputs: [
        ['Inspecting files. ', '<|tool_call>call:read{}<tool_call|>'],
        _answer,
      ],
    )..npuTurn = LiteRtLmNpuTurnPlacement.pending;
    backend.onPostTurnProbe = () {
      if (backend.runs == 2) {
        backend.npuTurn = LiteRtLmNpuTurnPlacement.cpuFallback;
      }
    };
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

    final result = events.whereType<StudioTurnCompletedEvent>().single.result;
    final now = DateTime.utc(2026);
    final conversation = StudioConversation.create(id: 'tool-turn', now: now)
        .appendChild(
          parentId: null,
          message: StudioMessage(
            id: 'assistant',
            role: StudioRole.assistant,
            text: result.text,
            metrics: result.metrics,
            createdAt: now,
          ),
        );
    const codec = StudioConversationCodec();
    final restored = codec.decodeJson(codec.encodeJson(conversation));
    expect(
      restored.nodes.single.metrics!.npuPlacementSummary?.turn,
      LiteRtLmNpuTurnPlacement.cpuFallback,
    );
  });

  test('per-round usage does not certify a multi-round turn', () async {
    final backend = _MetricsBackend(
      usage: const LlamaGenerationUsage(promptTokens: 9, completionTokens: 7),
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
    final metrics = _metrics(events);
    expect(metrics.promptTokens, 9);
    expect(metrics.hasRuntimeTokenCount, isFalse);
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

  test(
    'reasoning recovery stays plain on the first MTP fallback turn',
    () async {
      final backend = _MetricsBackend(
        runtime: LlamaRuntime.llamaCpp,
        unsupportedSpeculation: LlamaSpeculativeDecodingUnsupportedException(
          'Speculative session setup failed.',
          strategies: [SpeculativeDecodingStrategy.mtp],
        ),
        outputs: [
          ['<|channel>thought\nConsidering the answer.<channel|>'],
          _answer,
        ],
      );
      final events = await runTurn(
        backend,
        settings: _settings.copyWith(
          thinkingEnabled: true,
          speculativeMode: StudioSpeculativeMode.mtp,
        ),
      );

      expect(
        backend.generationParams.map((params) => params.speculativeDecoding),
        [true, false, false],
      );
      expect(
        backend.generationParams.map(
          (params) => params.speculativeDecodingConfig,
        ),
        [isNotNull, isNull, isNull],
      );
      expect(events.whereType<StudioSpeculativeFallbackEvent>(), hasLength(1));
      final result = events.whereType<StudioTurnCompletedEvent>().single.result;
      expect(result.thinkingText, 'Considering the answer.');
      expect(result.text, _answer.join());
    },
  );

  group('reasoning recovery follows effective MTP settings', () {
    void testRecovery(
      String name, {
      required List<bool> speculativeAttempts,
      List<StudioAttachment> attachments = const [],
      String? jsonSchema,
      int thinkingBudgetTokens = 0,
      LlamaUnsupportedException? unsupportedSpeculation,
    }) {
      test(name, () async {
        const answer = '{"answer":"done"}';
        final backend = _RecoveryBackend(
          unsupportedSpeculation: unsupportedSpeculation,
          outputs: [
            ['<|channel>thought\nConsidering the answer.<channel|>'],
            [answer],
          ],
        );
        final events = await runTurn(
          backend,
          settings: _settings.copyWith(
            thinkingEnabled: true,
            thinkingBudgetTokens: thinkingBudgetTokens,
            speculativeMode: StudioSpeculativeMode.mtp,
          ),
          attachments: attachments,
          jsonSchema: jsonSchema,
        );

        final params = backend.generationParams;
        expect(params.map((p) => p.speculativeDecoding), speculativeAttempts);
        expect(params.map((p) => p.speculativeDecodingConfig), [
          for (final speculative in speculativeAttempts)
            speculative ? isNotNull : isNull,
        ]);
        if (jsonSchema != null) {
          expect(params.map((p) => p.grammar), everyElement(isNotNull));
        }
        if (thinkingBudgetTokens > 0) {
          expect(params.first.thinkingBudget?.maxTokens, thinkingBudgetTokens);
        }
        expect(params.last.thinkingBudget, isNull);
        expect(events.whereType<StudioSpeculativeFallbackEvent>(), isEmpty);
        final result = events
            .whereType<StudioTurnCompletedEvent>()
            .single
            .result;
        expect(result.thinkingText, 'Considering the answer.');
        expect(result.text, answer);
      });
    }

    testRecovery(
      'media turns stay plain',
      speculativeAttempts: [false, false],
      attachments: const [
        StudioAttachment(
          id: 'image',
          kind: StudioAttachmentKind.image,
          name: 'image.png',
          localPath: 'image.png',
        ),
      ],
    );
    testRecovery(
      'JSON Schema turns stay plain',
      speculativeAttempts: [false, false],
      jsonSchema:
          '{"type":"object","properties":{"answer":{"type":"string"}},'
          '"required":["answer"],"additionalProperties":false}',
    );
    testRecovery(
      'turns with an explicit thinking cap stay plain',
      speculativeAttempts: [false, false],
      thinkingBudgetTokens: 64,
    );
    testRecovery(
      'plain retries after an untyped unsupported error stay plain',
      speculativeAttempts: [true, false, false],
      unsupportedSpeculation: LlamaUnsupportedException(
        'Bundled MTP requires the model to be loaded with loadMtp.',
      ),
    );
    testRecovery(
      'working MTP stays enabled',
      speculativeAttempts: [true, true],
    );
  });
}

class _RecoveryBackend extends _MetricsBackend
    implements BackendGenerationCapabilitiesSupport, BackendDirectMediaInput {
  _RecoveryBackend({required super.outputs, super.unsupportedSpeculation})
    : super(runtime: LlamaRuntime.llamaCpp);

  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      const BackendGenerationCapabilities(
        presencePenalty: false,
        minP: false,
        thinkingBudget: true,
        speculativeDecodingStrategies: {SpeculativeDecodingStrategy.mtp},
      );

  @override
  Future<({bool vision, bool audio})> directMediaInput() async =>
      (vision: true, audio: false);
}

class _LoadReportingBackend extends _MetricsBackend
    implements BackendLoadReporting {
  _LoadReportingBackend({
    this.failProbe = false,
    super.evalMs = null,
    List<List<String>>? outputs,
  }) : super(outputs: outputs ?? List.filled(6, _answer));

  final bool failProbe;
  int probes = 0;
  bool failLoad = false;
  bool failGeneration = false;
  LiteRtLmNpuTurnPlacement? npuTurn;
  ComputeDevice? _requestedDevice;
  FutureOr<void> Function()? onPostTurnPerf;
  FutureOr<void> Function()? onPostTurnProbe;

  @override
  Future<BackendPerfContextData?> getPerformanceContext(
    int contextHandle,
  ) async {
    if (runs > 0) await onPostTurnPerf?.call();
    return super.getPerformanceContext(contextHandle);
  }

  @override
  Future<int> modelLoad(String path, ModelParams params) {
    if (failLoad) throw StateError('Scripted model load failure');
    _requestedDevice = params.device;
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
    final requested = npuTurn != null
        ? ComputeDevice.npu
        : _requestedDevice ?? ComputeDevice.auto;
    final provisional = runs == 0;
    if (!provisional) await onPostTurnProbe?.call();
    if (requested != ComputeDevice.auto) {
      return LlamaLoadReport(
        runtime: runtime,
        requestedDevice: requested,
        device: requested,
        backendName: requested == ComputeDevice.npu ? 'NPU' : 'CPU',
        gpuLayers: 0,
        contextSize: 4096,
        threads: null,
        threadsBatch: null,
        liteRtLmNpuPlacement: npuTurn == null
            ? null
            : LiteRtLmNpuPlacementReport(
                compatibility: LiteRtLmNpuCompatibility.compatible,
                engine: LiteRtLmNpuEnginePlacement.admitted,
                turn: npuTurn!,
              ),
      );
    }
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
  expect(metrics.hasRuntimeTokenCount, isFalse);
  expect(
    StudioTurnMetrics.fromJson(metrics.toJson()).hasRuntimeTokenCount,
    isFalse,
  );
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
      recordedSpeculativeFlags.add(params.speculativeDecoding);
      if (params.speculativeDecoding) {
        preparedPrompt = null;
        cachedTokens = 0;
      }
      final failure = speculativeFailure;
      if (params.speculativeDecoding && failure != null) {
        return Stream.error(failure);
      }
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
_prefixWorkspace(
  DirectLlamaInferencePort port, {
  StudioConversationStore? conversationStore,
}) async {
  final kv = InMemoryKeyValueStore();
  final shell = StudioShellController(keyValueStore: kv);
  final skills = SkillRegistry(keyValueStore: kv);
  final storage = FakeStudioStoragePort();
  final chat = ChatWorkspaceController(
    conversationStore: conversationStore ?? KeyValueConversationStore(kv),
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

class _GatedConversationStore extends KeyValueConversationStore {
  _GatedConversationStore() : super(InMemoryKeyValueStore());

  bool delayNextSave = false;
  final saveEntered = Completer<void>();
  final releaseSave = Completer<void>();

  @override
  Future<void> save(StudioConversation conversation) async {
    if (delayNextSave) {
      delayNextSave = false;
      saveEntered.complete();
      await releaseSave.future;
    }
    await super.save(conversation);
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
    this.unsupportedSpeculation,
  });

  @override
  final LlamaRuntime runtime;
  final LlamaGenerationUsage? usage;
  final List<List<String>> outputs;
  final double? evalMs;
  final LlamaUnsupportedException? unsupportedSpeculation;
  final generationParams = <GenerationParams>[];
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
    generationParams.add(params);
    final failure = unsupportedSpeculation;
    if (failure != null && params.isSpeculativeDecodingEnabled) {
      throw failure;
    }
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
