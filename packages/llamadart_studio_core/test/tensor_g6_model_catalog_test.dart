import 'dart:convert';
import 'dart:io';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

void main() {
  test('G6 Gemma advertises tools on the pinned publisher artifact', () {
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
    expect(
      model.supportsVision || model.supportsAudio || model.supportsThinking,
      isFalse,
    );
    expect(model.supportsToolCalling, isTrue);
    expect(model.isRecommended, isFalse);
    expect(model.preset.contextSize, 4096);
    expect(
      CuratedModelCatalog.byId('gemma-4-e2b-litertlm')!.sizeBytes,
      2588147712,
    );
  });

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

  test('LiteRT-LM NPU turns suppress saved thinking settings', () async {
    final fixture = await _NpuTurnFixture.load();
    final port = fixture.port;
    final backend = fixture.backend;
    final events = await port.streamTurn(fixture.request).toList();

    final npuTurn = backend.chatRequests.single;
    expect(npuTurn.enableThinking, isFalse);
    expect(npuTurn.chatTemplateKwargs, {
      'enable_thinking': false,
      'thinking': false,
      'reasoning': false,
    });
    expect(npuTurn.thinkingBudget, isNull);
    expect(
      events.whereType<StudioTurnCompletedEvent>().single.result.text,
      'hello',
    );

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

  test('Tensor auto tools run once and send the result back to chat', () async {
    final fixture = await _NpuTurnFixture.load();
    fixture.backend.toolCall =
        '<|tool_call>call:getWeather{"city":"Paris"}<tool_call|>';
    final events = await fixture.port.streamTurn(fixture.request).toList();

    expect(fixture.backend.chatRequests, hasLength(2));
    final first = fixture.backend.chatRequests.first;
    expect(first.tools!.single.name, 'getWeather');
    expect(first.toolChoice, ToolChoice.auto);
    expect(events.whereType<StudioToolAvailabilityEvent>(), isEmpty);

    final result = events.whereType<StudioTurnCompletedEvent>().single.result;
    final invocation = result.toolInvocations.single;
    expect(invocation.name, 'getWeather');
    expect(invocation.isError, isFalse);
    expect(invocation.isRunning, isFalse);
    expect(result.text, 'hello');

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
    settings: const StudioSettings(
      thinkingEnabled: true,
      thinkingBudgetTokens: 64,
      toolsEnabled: true,
      enabledBuiltInTools: ['getWeather'],
    ),
  );
}

class _RecordingChatBackend extends _RecordingBackend
    implements
        BackendNativeChatGeneration,
        BackendRuntimeIdentity,
        BackendGenerationCapabilitiesSupport {
  String? toolCall;

  final chatRequests =
      <
        ({
          List<LlamaChatMessage> messages,
          ToolChoice toolChoice,
          bool enableThinking,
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
  Future<Map<String, String>> modelMetadata(int modelHandle) async => {
    ...await super.modelMetadata(modelHandle),
    'tokenizer.chat_template':
        '{#- OpenAI Chat Completions: <|turn> <turn|> #}{{ messages | tojson }}',
  };

  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      const BackendGenerationCapabilities(
        presencePenalty: false,
        minP: false,
        thinkingBudget: true,
      );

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
  }) async* {
    chatRequests.add((
      messages: List.of(messages),
      toolChoice: toolChoice,
      enableThinking: enableThinking,
      chatTemplateKwargs: chatTemplateKwargs,
      thinkingBudget: params.thinkingBudget,
      tools: tools,
    ));
    yield utf8.encode(
      tools != null && chatRequests.length == 1 ? toolCall ?? 'hello' : 'hello',
    );
  }
}
