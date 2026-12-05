import 'dart:convert';
import 'dart:io';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_service.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

void main() {
  test(
    'G6 Gemma advertises tools and opt-in thinking on the pinned artifact',
    () {
      final model = CuratedModelCatalog.byId('gemma-4-e2b-litertlm-tensor-g6');
      expect(model, isNotNull);
      expect(model!.filename, 'gemma-4-E2B-it_Google_Tensor_G6.litertlm');
      expect(
        model.sourceUri,
        contains('/2e12bfd869b2962984f97a1f2a26807316d534cc/'),
      );
      expect(model.sizeBytes, 3453960202);
      expect(
        model.sha256,
        'd6cbe8d625f4965a8c32565f65ae774d19598d0d967a4c2101a7e04988daaf58',
      );
      expect(model.publisher, contains('LiteRT Community'));
      expect(model.publisher, contains('Apache-2.0'));
      expect(model.supportsVision || model.supportsAudio, isFalse);
      expect(model.supportsThinking, isTrue);
      expect(model.supportsToolCalling, isTrue);
      expect(model.isRecommended, isFalse);
      expect(model.preset.contextSize, 4096);
      expect(model.preset.thinkingEnabled, isFalse);
      expect(model.preset.thinkingBudgetTokens, 0);
      expect(
        CuratedModelCatalog.byId('gemma-4-e2b-litertlm')!.sizeBytes,
        2588147712,
      );
    },
  );

  test(
    'verified Tensor G6 load forwards NPU device with dispatch auto-discovery',
    () async {
      const model = CuratedModelCatalog.tensorG6Gemma;
      final directory = await Directory.systemTemp.createTemp(
        'studio_tensor_g6_test_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = await File(
        '${directory.path}/${model.filename}',
      ).writeAsString('Test fixture');
      final backend = _RecordingBackend();
      final port = DirectLlamaInferencePort(
        backend: backend,
        androidNpu: const StudioAndroidNpu.available('/app/lib/arm64'),
      );
      addTearDown(port.dispose);
      final source = ModelSource.path(file.path);
      await expectLater(
        port.loadModel(
          assets: ResolvedModelAssets(descriptor: model, primarySource: source),
          settings: const StudioSettings(),
          isWeb: false,
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(backend.modelParams, isNull);
      await port.loadModel(
        assets: ResolvedModelAssets(
          descriptor: model,
          primarySource: source,
          verifiedPrimarySha256: model.sha256,
        ),
        settings: const StudioSettings(contextSize: 8192),
        isWeb: false,
      );
      final params = backend.modelParams! as LiteRtLmModelParams;
      expect(params.device, ComputeDevice.npu);
      expect(params.dispatchLibDir, isNull);
      expect(params.contextSize, 4096);
    },
  );

  test('generic LiteRT-LM loads forward the automatic device', () async {
    final model = CuratedModelCatalog.byId('gemma-4-e2b-litertlm')!;
    final directory = await Directory.systemTemp.createTemp('studio_auto_');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File(
      '${directory.path}/${model.filename}',
    ).writeAsString('Test fixture');
    final backend = _RecordingBackend();
    final port = DirectLlamaInferencePort(
      backend: backend,
      androidNpu: const StudioAndroidNpu.available('/app/lib/arm64'),
    );
    addTearDown(port.dispose);

    await port.loadModel(
      assets: ResolvedModelAssets(
        descriptor: model,
        primarySource: ModelSource.path(file.path),
      ),
      settings: const StudioSettings(computeDevice: ComputeDevice.auto),
      isWeb: false,
    );

    final params = backend.modelParams! as LiteRtLmModelParams;
    expect(params.device, ComputeDevice.auto);
    expect(params.dispatchLibDir, isNull);
  });

  test('custom loads must use the catalog entry for the G6 filename', () async {
    final directory = await Directory.systemTemp.createTemp(
      'studio_g6_custom_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final backend = _RecordingBackend();
    final port = DirectLlamaInferencePort(
      backend: backend,
      androidNpu: const StudioAndroidNpu.available('/app/lib/arm64'),
    );
    addTearDown(port.dispose);
    const filename = 'gemma-4-E2B-it_Google_Tensor_G6.litertlm';
    final file = await File(
      '${directory.path}/$filename',
    ).writeAsString('Unverified');
    await expectLater(
      port.loadCustomSource(
        descriptor: StudioModelDescriptor(
          id: 'custom:${file.path}',
          name: filename,
          description: 'User-provided file',
          category: StudioModelCategory.chat,
          filename: filename,
          sourceUri: file.path,
        ),
        settings: const StudioSettings(),
        isWeb: false,
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          contains('verified Model Hub entry'),
        ),
      ),
    );
    expect(backend.modelParams, isNull);
  });

  for (final (mediaTek, requested, enabled) in [
    (false, true, true),
    (false, false, false),
    (true, true, false),
  ]) {
    test(
      'NPU thinking follows model and opt-in ($mediaTek, $requested)',
      () async {
        final fixture = await _NpuTurnFixture.load(mediaTek: mediaTek);
        await fixture.port
            .streamTurn(fixture.requestWith(thinkingEnabled: requested))
            .drain<void>();
        final turn = fixture.backend.chatRequests.single;
        expect(turn.enableThinking, enabled);
        expect(turn.chatTemplateKwargs?['enable_thinking'], enabled);
        expect(
          turn.chatTemplateKwargs!.keys,
          isNot(contains('thinking_budget')),
        );
        expect(
          turn.chatTemplateKwargs!.keys,
          isNot(contains('reasoning_budget')),
        );
        expect(
          turn.chatTemplateKwargs!.keys,
          isNot(contains('max_thinking_tokens')),
        );
        expect(turn.thinkingBudget, isNull);
      },
    );
  }

  for (final (name, answer) in [
    ('separates reasoning from the answer', '28 x 17 = 476'),
    ('completes with only reasoning at the token limit', ''),
  ]) {
    test('Tensor publisher reply $name', () async {
      final fixture = await _NpuTurnFixture.load();
      const reasoning = r'''Thinking Process:

1.  **Goal:** Calculate $28 \times 17$.
2.  **Method 1: Standard Multiplication (Distributive Property)**
    *   Break down 28: $28 = 20 + 8$ (or $28 = 30 - 2$)
    *   $28 \times 17 = 28 \times (10 + 7)$
    *   $28 \times 10 = 280$
    *   $28 \times 7$:
        *   $20 \times 7 = 140$
        *   $8 \times 7 = 56$
        *   $140 + 56 = 196$
    *   Combine: $280 + 19''';
      fixture.backend.replies = [
        '<|chan',
        'nel>thought\n',
        reasoning,
        if (answer.isNotEmpty) ...['<chan', 'nel|>$answer'],
      ];
      fixture.backend.firstReplyLimit = answer.isEmpty
          ? BackendGenerationLimit.maxTokens
          : null;
      final maxTokens = answer.isEmpty ? 128 : 2048;
      final events = <StudioTurnEvent>[];
      LlamaInferenceException? failure;
      try {
        await fixture.port
            .streamTurn(
              fixture.requestWith(maxTokens: maxTokens, toolsEnabled: false),
            )
            .forEach(events.add);
      } on LlamaInferenceException catch (error) {
        failure = error;
      }

      expect(
        events.whereType<StudioThinkingDeltaEvent>().map((e) => e.delta).join(),
        reasoning,
      );
      expect(
        events.whereType<StudioTextDeltaEvent>().map((e) => e.delta).join(),
        answer,
      );
      expect(
        fixture.backend.chatRequests.map(
          (request) => (request.enableThinking, request.maxTokens),
        ),
        [(true, maxTokens)],
      );
      expect(failure, isNull);
      final result = events.whereType<StudioTurnCompletedEvent>().single.result;
      expect(result.thinkingText, reasoning);
      expect(result.text, answer);
      expect(result.metrics.reachedTokenLimit, answer.isEmpty);
    });
  }

  test(
    'Tensor publisher reply recovers reasoning after a normal stop',
    () async {
      final fixture = await _NpuTurnFixture.load();
      const reasoning = 'I can multiply 28 by 17.';
      const answer = '28 x 17 = 476';
      final backend = fixture.backend
        ..replies = ['<|channel>thought\n$reasoning<channel|>']
        ..recoveryReply = answer;
      final events = await fixture.port
          .streamTurn(fixture.requestWith(maxTokens: 128, toolsEnabled: false))
          .toList();

      expect(
        backend.chatRequests.map(
          (turn) => (turn.enableThinking, turn.maxTokens),
        ),
        [(true, 128), (false, 512)],
      );
      expect(
        events.whereType<StudioThinkingDeltaEvent>().map((e) => e.delta).join(),
        reasoning,
      );
      expect(
        events.whereType<StudioTextDeltaEvent>().map((e) => e.delta).join(),
        answer,
      );
      final result = events.whereType<StudioTurnCompletedEvent>().single.result;
      expect(result.thinkingText, reasoning);
      expect(result.text, answer);
      expect(result.metrics.reachedTokenLimit, isFalse);
    },
  );

  test('LiteRT-LM CPU turns keep the explicit thinking budget', () async {
    final fixture = await _NpuTurnFixture.load();
    final port = fixture.port;
    final backend = fixture.backend;

    final generic = CuratedModelCatalog.byId('gemma-4-e2b-litertlm')!;
    await port.loadModel(
      assets: ResolvedModelAssets(
        descriptor: generic,
        primarySource: ModelSource.path(fixture.path),
      ),
      settings: const StudioSettings(computeDevice: ComputeDevice.cpu),
      isWeb: false,
    );
    await port.streamTurn(fixture.request).drain<void>();
    final cpuTurn = backend.chatRequests.last;
    expect(cpuTurn.enableThinking, isTrue);
    expect(cpuTurn.chatTemplateKwargs?['enable_thinking'], isTrue);
    expect(cpuTurn.chatTemplateKwargs?['thinking_budget'], 64);
    expect(cpuTurn.thinkingBudget?.maxTokens, 64);
  });

  test('LiteRT-LM CPU still recovers reasoning-only replies', () async {
    final fixture = await _NpuTurnFixture.load();
    final generic = CuratedModelCatalog.byId('gemma-4-e2b-litertlm')!;
    await fixture.port.loadModel(
      assets: ResolvedModelAssets(
        descriptor: generic,
        primarySource: ModelSource.path(fixture.path),
      ),
      settings: const StudioSettings(computeDevice: ComputeDevice.cpu),
      isWeb: false,
    );
    final backend = fixture.backend
      ..replies = ['<|channel>thought\nPartial reasoning']
      ..firstReplyLimit = BackendGenerationLimit.maxTokens
      ..recoveryReply = 'Recovered answer';
    final events = await fixture.port
        .streamTurn(fixture.requestWith(maxTokens: 128))
        .toList();

    expect(
      backend.chatRequests.map((turn) => (turn.enableThinking, turn.maxTokens)),
      [(true, 128), (false, 512)],
    );
    final result = events.whereType<StudioTurnCompletedEvent>().single.result;
    expect(result.thinkingText, 'Partial reasoning');
    expect(result.text, 'Recovered answer');
  });

  test('Tensor thinking and auto tools share the tool result round', () async {
    final fixture = await _NpuTurnFixture.load();
    fixture.backend.toolCall =
        '<|channel>thought\nI need the weather in Paris<channel|>'
        '<|tool_call>call:getWeather{"city":"Paris"}<tool_call|>';
    final events = await fixture.port.streamTurn(fixture.request).toList();

    expect(fixture.backend.chatRequests, hasLength(2));
    final first = fixture.backend.chatRequests.first;
    expect(first.tools!.single.name, 'getWeather');
    expect(first.toolChoice, ToolChoice.auto);
    expect(
      fixture.backend.chatRequests.every((turn) => turn.enableThinking),
      isTrue,
    );
    expect(events.whereType<StudioToolAvailabilityEvent>(), isEmpty);

    final result = events.whereType<StudioTurnCompletedEvent>().single.result;
    final invocation = result.toolInvocations.single;
    expect(invocation.name, 'getWeather');
    expect(invocation.isError, isFalse);
    expect(invocation.isRunning, isFalse);
    expect(result.text, 'hello');
    expect(result.thinkingText, 'I need the weather in Paris');

    final toolMessage = fixture.backend.chatRequests.last.messages.last;
    expect(toolMessage.role, LlamaChatRole.tool);
    final toolResult = toolMessage.parts.single as LlamaToolResultContent;
    expect(toolResult.id, invocation.id);
    expect(toolResult.name, 'getWeather');
    expect(toolResult.result, jsonDecode(invocation.resultJson!));
    expect(toolResult.result, containsPair('city', 'Paris'));
  });

  test(
    'MediaTek NPU turns explain why requested tools are unavailable',
    () async {
      final fixture = await _NpuTurnFixture.load(mediaTek: true);
      final events = await fixture.port.streamTurn(fixture.request).toList();
      final notice = events
          .whereType<StudioToolAvailabilityEvent>()
          .single
          .notices
          .single;
      expect(notice.toolName, 'getWeather');
      expect(
        notice.reason,
        'This NPU model runs text chat only. Choose a compatible CPU or GPU model to use tools and reasoning.',
      );
      expect(fixture.backend.chatRequests.single.tools, isNull);
    },
  );

  for (final (choice, name) in [
    (ToolChoice.required, null),
    (ToolChoice.auto, 'getWeather'),
  ]) {
    test(
      'Tensor refuses required tools ($choice, $name) before generation',
      () async {
        final fixture = await _NpuTurnFixture.load();
        await expectLater(
          fixture.port
              .streamTurn(
                fixture.requestWith(toolChoice: choice, requiredToolName: name),
              )
              .toList(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('ToolChoice.required'),
                contains('Android LiteRT-LM NPU'),
              ),
            ),
          ),
        );
        expect(fixture.backend.chatRequests, isEmpty);
        expect(fixture.backend.recordedSpeculativeFlags, isEmpty);
      },
    );
  }

  test(
    'wrong SoC, missing dispatch, generic model and Web refuse explicit NPU',
    () {
      const model = CuratedModelCatalog.tensorG6Gemma;
      const npu = StudioAndroidNpu.available('/app/lib/arm64');
      final generic = CuratedModelCatalog.byId('gemma-4-e2b-litertlm')!;
      const settings = StudioSettings(computeDevice: ComputeDevice.npu);
      for (final (host, model, isWeb, reason) in [
        (
          const StudioAndroidNpu.unavailable('Wrong SoC'),
          model,
          false,
          'Wrong SoC',
        ),
        (
          const StudioAndroidNpu.unavailable('Missing dispatch'),
          model,
          false,
          'Missing dispatch',
        ),
        (npu, generic, false, 'verified Tensor G6'),
        (npu, model, true, 'Android arm64'),
      ]) {
        expect(
          () => host.modelParams(
            descriptor: model,
            settings: settings,
            isWeb: isWeb,
            verifiedPrimarySha256: model.sha256,
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'reason',
              contains(reason),
            ),
          ),
        );
      }
      expect(
        npu.modelParams(
          descriptor: generic,
          settings: const StudioSettings(),
          isWeb: false,
        ),
        isNull,
      );
    },
  );

  test('Tensor model opts in to thinking and preserves it on reload', () async {
    final storage = FakeStudioStoragePort();
    final inference = UnloadedThenReadyInferencePort();
    final shell = StudioShellController(keyValueStore: InMemoryKeyValueStore());
    final hub = ModelHubController(
      deps: StudioStorageAndInferenceDeps(
        storagePort: storage,
        inferencePort: inference,
        shellController: shell,
      ),
      isWeb: false,
      isMobile: true,
      androidNpu: const StudioAndroidNpu.available('/app/lib/arm64'),
    );
    addTearDown(() async {
      await hub.dispose();
      await storage.dispose();
      await inference.dispose();
      await shell.dispose();
    });
    await shell.initialize();
    await hub.initialize();
    await hub.activateChatModel(CuratedModelCatalog.tensorG6Gemma);
    expect(
      inference.runtimeStore.state.activeDescriptor,
      CuratedModelCatalog.tensorG6Gemma,
    );
    expect(shell.currentSettings.thinkingEnabled, isFalse);
    await shell.updateSettings((s) => s.copyWith(thinkingEnabled: true));
    await hub.reloadActiveModel();
    expect(shell.currentSettings.thinkingEnabled, isTrue);
  });

  test(
    'restoring G6 on an incompatible host reports the reason safely',
    () async {
      final storage = FakeStudioStoragePort();
      final inference = FakeInferencePort();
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
        isMobile: true,
        androidNpu: const StudioAndroidNpu.unavailable(
          'Missing dispatch library',
        ),
      );
      addTearDown(() async {
        await hub.dispose();
        await storage.dispose();
        await inference.dispose();
        await shell.dispose();
      });
      await shell.initialize();
      const model = CuratedModelCatalog.tensorG6Gemma;
      await shell.updateSettings(
        (s) => s.copyWith(
          autoLoadLastModel: true,
          activeModelId: model.id,
          computeDevice: ComputeDevice.npu,
        ),
      );
      await hub.initialize();
      expect(hub.state.activationErrorMessage, 'Missing dispatch library');
      expect(hub.state.activatingDescriptor, isNull);
      expect(hub.bestAutoLoadChatModel(), isNull);
      expect(shell.currentSettings.activeModelId, model.id);
      expect(shell.currentSettings.computeDevice, ComputeDevice.npu);
    },
  );
}

class _RecordingBackend extends FakeSpeculativeFallbackBackend {
  ModelParams? modelParams;

  @override
  Future<int> modelLoad(String path, ModelParams params) {
    modelParams = params;
    return super.modelLoad(path, params);
  }
}

class _NpuTurnFixture {
  _NpuTurnFixture(this.port, this.backend, this.path);

  final DirectLlamaInferencePort port;
  final _RecordingChatBackend backend;
  final String path;

  static Future<_NpuTurnFixture> load({bool mediaTek = false}) async {
    final directory = await Directory.systemTemp.createTemp('studio-npu-ux-');
    addTearDown(() => directory.delete(recursive: true));
    final model = mediaTek
        ? StudioAndroidNpu.mediaTekModel(
            '${directory.path}/${StudioAndroidNpu.mediaTekFilename}',
          )
        : CuratedModelCatalog.tensorG6Gemma;
    final file = await File(
      '${directory.path}/${model.filename}',
    ).writeAsString('Test fixture');
    final backend = _RecordingChatBackend();
    final port = DirectLlamaInferencePort(
      backend: backend,
      androidNpu: StudioAndroidNpu.available(
        '/app/lib/arm64',
        vendor: mediaTek
            ? LiteRtLmNpuVendor.mediaTek
            : LiteRtLmNpuVendor.googleTensor,
      ),
    );
    addTearDown(port.dispose);
    await port.loadModel(
      assets: ResolvedModelAssets(
        descriptor: model,
        primarySource: ModelSource.path(file.path),
        verifiedPrimarySha256: model.sha256,
      ),
      settings: const StudioSettings(),
      isWeb: false,
    );
    return _NpuTurnFixture(port, backend, file.path);
  }

  StudioTurnRequest get request => requestWith();

  StudioTurnRequest requestWith({
    ToolChoice toolChoice = ToolChoice.auto,
    String? requiredToolName,
    bool thinkingEnabled = true,
    bool toolsEnabled = true,
    int maxTokens = 2048,
  }) => StudioTurnRequest(
    toolChoice: toolChoice,
    requiredToolName: requiredToolName,
    history: [
      StudioMessage(
        id: 'user',
        role: StudioRole.user,
        text: 'Hello',
        createdAt: DateTime.utc(2026),
      ),
    ],
    settings: StudioSettings(
      thinkingEnabled: thinkingEnabled,
      thinkingBudgetTokens: 64,
      maxTokens: maxTokens,
      toolsEnabled: toolsEnabled,
      enabledBuiltInTools: ['getWeather'],
    ),
  );
}

class _RecordingChatBackend extends _RecordingBackend
    implements
        BackendNativeChatGeneration,
        BackendGenerationLimitReporting,
        BackendRuntimeIdentity,
        BackendGenerationCapabilitiesSupport {
  String? toolCall;
  List<String> replies = ['hello'];
  String? recoveryReply;
  BackendGenerationLimit? firstReplyLimit;
  final _limits = Expando<BackendGenerationLimit>();
  Map<String, String> _metadata = {};

  final chatRequests =
      <
        ({
          List<LlamaChatMessage> messages,
          ToolChoice toolChoice,
          bool enableThinking,
          int maxTokens,
          Map<String, dynamic>? chatTemplateKwargs,
          ThinkingBudget? thinkingBudget,
          List<ToolDefinition>? tools,
        })
      >[];

  @override
  LlamaRuntime get runtime => LlamaRuntime.liteRtLm;

  @override
  bool get supportsNativeChatGeneration => true;

  @override
  Future<int> modelLoad(String path, ModelParams params) async {
    final service = LiteRtLmService();
    try {
      final handle = await service.loadModel(
        path,
        const ModelParams(device: ComputeDevice.cpu),
      );
      _metadata = service.getMetadata(handle);
    } finally {
      service.dispose();
    }
    return super.modelLoad(path, params);
  }

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async => _metadata;

  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      const BackendGenerationCapabilities(
        presencePenalty: false,
        minP: false,
        thinkingBudget: true,
      );

  @override
  BackendGenerationLimit? generationLimitOf(Stream<List<int>> generation) =>
      _limits[generation];

  @override
  Stream<List<int>> generateChat(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    List<ToolDefinition>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? chatTemplateKwargs,
    String? sourceLangCode,
    String? targetLangCode,
    DateTime? templateNow,
  }) {
    chatRequests.add((
      messages: List.of(messages),
      toolChoice: toolChoice,
      enableThinking: enableThinking,
      maxTokens: params.maxTokens,
      chatTemplateKwargs: chatTemplateKwargs,
      thinkingBudget: params.thinkingBudget,
      tools: tools,
    ));
    final first = chatRequests.length == 1;
    final singleReply = first
        ? (tools == null ? null : toolCall)
        : recoveryReply;
    late final Stream<List<int>> generation;
    Stream<List<int>> generateOutput() async* {
      for (final reply in singleReply == null ? replies : [singleReply]) {
        yield utf8.encode(reply);
      }
      if (first) _limits[generation] = firstReplyLimit;
    }

    generation = generateOutput();
    return generation;
  }
}
