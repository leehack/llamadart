@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:dinja/dinja.dart';
import 'package:llamadart/llamadart.dart' as api;
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_bundle_template.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_backend.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_cache.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_model_link.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_embedding.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_chat_templates.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_gpu_adapter.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_last_error.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_legacy_service_client.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_npu_dispatch_resolver.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_tensor_npu_guard.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_platform.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_service.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime_client_contract.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_v1_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/worker.dart';
import 'package:llamadart/src/backends/native/native_backend.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:llamadart/src/core/engine/chat_template_renderer.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/llama_logger.dart';
import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/models/config/compute_device.dart';
import 'package:llamadart/src/core/models/config/flash_attention.dart';
import 'package:llamadart/src/core/models/config/gpu_backend.dart';
import 'package:llamadart/src/core/models/config/kv_cache_type.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:llamadart/src/core/models/config/lora_config.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:llamadart/src/core/models/inference/tool_choice.dart';
import 'package:llamadart/src/core/models/tools/tool_definition.dart';
import 'package:llamadart/src/core/models/tools/tool_param.dart';
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../support/litert_lm_content_templates.dart';
import '../../../support/litert_lm_gpu_caches.dart';
import '../../../support/read_only_directory.dart';
import '../../../support/suite_system_temp.dart';

void main() {
  final suiteTemp = useSuiteSystemTemp();
  late Directory tempDir;
  late File modelFile;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'llamadart_litert_service_test_',
    );
    modelFile = File('${tempDir.path}/model.litertlm');
    await modelFile.writeAsString('fake model');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  final nonDefaultTurns = [
    (
      mode: 'speculative',
      messages: const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Say hello'),
      ],
      params: const GenerationParams(maxTokens: 32, speculativeDecoding: true),
      visionBackend: null,
      audioBackend: null,
    ),
    for (final vision in [true, false])
      (
        mode: vision ? 'vision' : 'audio',
        messages: [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              const LlamaTextContent('Describe'),
              if (vision)
                LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3]))
              else
                LlamaAudioContent(bytes: Uint8List.fromList([1, 2, 3])),
            ],
          ),
        ],
        params: const GenerationParams(maxTokens: 32),
        visionBackend: vision ? 'cpu' : null,
        audioBackend: vision ? null : 'cpu',
      ),
  ];

  group('native JSON Schema admission', () {
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);
    late _FakeLiteRtLmRuntimeClient client;
    late LiteRtLmService service;
    setUp(() async {
      client = _FakeLiteRtLmRuntimeClient()
        ..jsonSchemaSupport = true
        ..finishReason = LiteRtLmFinishReason.stop;
      service = LiteRtLmService(
        clientFactory: () => client,
        jsonSchemaQualifiedBackends: () => {'cpu', 'gpu'},
      );
      await service.loadModel(
        (await modelFile.copy('${tempDir.path}/Qwen3-0.6B.litertlm')).path,
        params,
      );
    });
    tearDown(() => service.dispose());
    test(
      'constructs a model provider before admitting and sends a per-request schema',
      () async {
        final context = service.createContext(1, params);
        await service.prepareJsonSchemaChat();
        expect(client.lastJsonSchemaConfig, isTrue);
        final stream = service
            .generateJsonSchemaChat(
              context,
              const [
                LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'p'),
              ],
              const GenerationParams(),
              jsonSchema: '{"type":"object"}',
            )
            .toList();
        await client.generateStarted.future;
        expect(client.lastJsonSchemaConfig, isTrue);
        expect(client.lastJsonSchema, '{"type":"object"}');
        client.generated.add('{}');
        await client.generated.close();
        expect(await stream, [utf8.encode('{}')]);
      },
    );
    final hostHasGpu = liteRtLmAvailableNativeBackendsForCurrentPlatform()
        .contains('gpu');
    test(
      'admits the GPU delegate',
      skip: hostHasGpu
          ? null
          : 'needs a host with a LiteRT-LM GPU backend to select the delegate',
      () async {
        service.dispose();
        service = LiteRtLmService(
          clientFactory: () => client,
          jsonSchemaQualifiedBackends: () => {'cpu', 'gpu'},
        );
        await service.loadModel(
          '${tempDir.path}/Qwen3-0.6B.litertlm',
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
        );
        await service.prepareJsonSchemaChat();
        expect(client.lastBackend, 'gpu');
        expect(client.lastJsonSchemaConfig, isTrue);
      },
    );
    for (final excluded in ['host', 'family', 'template']) {
      test('rejects unqualified $excluded before native admission', () async {
        service.dispose();
        service = LiteRtLmService(
          clientFactory: () => client,
          jsonSchemaQualifiedBackends: () =>
              excluded == 'host' ? const {} : {'cpu', 'gpu'},
        );
        final selected = excluded == 'template'
            ? const ModelParams(
                liteRtLmBackend: LiteRtLmBackendPreference.cpu,
                chatTemplate: '{{ messages }}',
              )
            : params;
        await service.loadModel(
          excluded == 'family'
              ? modelFile.path
              : '${tempDir.path}/Qwen3-0.6B.litertlm',
          selected,
        );
        await expectLater(
          service.prepareJsonSchemaChat(),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(client.createConversationCount, 0);
        expect(client.generateCount, 0);
      });
    }
    group('default qualification table', () {
      tearDown(() => debugLiteRtLmAbiOverride = null);
      const hardwareGpu = LiteRtLmVulkanAdapters.devices([
        LiteRtLmVulkanAdapter(name: 'GPU', deviceType: 2),
      ]);
      LiteRtLmService tableService({
        LiteRtLmVulkanAdapters adapters = hardwareGpu,
        Set<String> Function()? qualified,
      }) => LiteRtLmService(
        clientFactory: () => client,
        probeGpuAdapters: () => adapters,
        jsonSchemaQualifiedBackends: qualified,
      );
      Future<void> expectRefused(
        String backend, {
        bool beforeEngine = true,
        String? hint,
      }) async {
        await expectLater(
          service.prepareJsonSchemaChat(),
          throwsA(
            isA<LlamaUnsupportedException>()
                .having(
                  (e) => e.message,
                  'message',
                  contains('not qualified for the LiteRT-LM $backend'),
                )
                .having(
                  (e) => e.message,
                  'hint',
                  hint == null ? anything : contains(hint),
                ),
          ),
        );
        expect(client.createConversationCount, 0);
        if (beforeEngine) expect(client.lastBackend, isNull);
      }

      const expected = <Abi, Set<String>>{
        Abi.macosArm64: {'cpu', 'gpu'},
        Abi.iosArm64: {'cpu', 'gpu'},
        Abi.androidArm64: {'cpu', 'gpu'},
        Abi.androidX64: {},
        Abi.linuxX64: {'cpu', 'gpu'},
        Abi.linuxArm64: {'cpu'},
        Abi.windowsX64: {'cpu', 'gpu'},
        Abi.macosX64: {},
      };
      for (final MapEntry(key: abi, value: backends) in expected.entries) {
        for (final backend in ['cpu', 'gpu']) {
          final admitted = backends.contains(backend);
          test(
            '${admitted ? 'admits' : 'refuses'} $backend on $abi',
            skip: backend == 'gpu' && !hostHasGpu
                ? 'needs a host with a LiteRT-LM GPU backend'
                : null,
            () async {
              service.dispose();
              service = tableService();
              await service.loadModel(
                '${tempDir.path}/Qwen3-0.6B.litertlm',
                backend == 'cpu'
                    ? params
                    : const ModelParams(
                        liteRtLmBackend: LiteRtLmBackendPreference.gpu,
                      ),
              );
              debugLiteRtLmAbiOverride = abi;
              if (admitted) {
                await service.prepareJsonSchemaChat();
                expect(client.lastBackend, backend);
                expect(client.lastJsonSchemaConfig, isTrue);
              } else {
                await expectRefused(backend);
              }
            },
          );
        }
      }
      for (final abi in [Abi.linuxArm64]) {
        test(
          'refuses the deprecated gpu backend override on $abi',
          skip: hostHasGpu ? null : 'needs a host with a LiteRT-LM GPU backend',
          () async {
            service.dispose();
            service = tableService();
            await service.loadModel(
              '${tempDir.path}/Qwen3-0.6B.litertlm',
              const ModelParams(),
              backendOverride: 'gpu',
            );
            debugLiteRtLmAbiOverride = abi;
            await expectRefused('gpu');
          },
        );
      }
      test(
        'refuses an automatic GPU load that runs on an unqualified CPU',
        skip: liteRtLmDefaultNativeBackendForCurrentPlatform() == 'gpu'
            ? null
            : 'needs a host whose automatic LiteRT-LM backend is the GPU',
        () async {
          service.dispose();
          service = tableService(
            adapters: const LiteRtLmVulkanAdapters.devices([
              LiteRtLmVulkanAdapter(
                name: 'llvmpipe',
                deviceType: vulkanPhysicalDeviceTypeCpu,
              ),
            ]),
            qualified: () => {'gpu'},
          );
          await service.loadModel(
            '${tempDir.path}/Qwen3-0.6B.litertlm',
            const ModelParams(),
          );
          await expectRefused('cpu', beforeEngine: false);
          expect(client.lastBackend, 'cpu');
        },
      );
      for (final fallsBack in [false, true]) {
        test(
          'admits an automatic load on androidArm64 that '
          '${fallsBack ? 'falls back to the CPU' : 'runs on the GPU'}',
          skip: liteRtLmDefaultNativeBackendForCurrentPlatform() == 'gpu'
              ? null
              : 'needs a host whose automatic LiteRT-LM backend is the GPU',
          () async {
            final gpu = _FakeLiteRtLmRuntimeClient(
              initializeError: fallsBack
                  ? LiteRtLmEngineCreateError('delegate init failed.')
                  : null,
            )..jsonSchemaSupport = true;
            final cpu = _FakeLiteRtLmRuntimeClient()..jsonSchemaSupport = true;
            final clients = [gpu, if (fallsBack) cpu];
            var next = 0;
            service.dispose();
            service = LiteRtLmService(
              clientFactory: () => clients[next++],
              probeGpuAdapters: () => hardwareGpu,
              useTempCacheDir: false,
            );
            await service.loadModel(
              '${tempDir.path}/Qwen3-0.6B.litertlm',
              const ModelParams(),
            );
            debugLiteRtLmAbiOverride = Abi.androidArm64;
            await service.prepareJsonSchemaChat();
            final active = fallsBack ? cpu : gpu;
            expect(active.lastBackend, fallsBack ? 'cpu' : 'gpu');
            expect(active.lastJsonSchemaConfig, isTrue);
          },
        );
      }
      test(
        'names the qualified devices in a refusal',
        skip: hostHasGpu ? null : 'needs a host with a LiteRT-LM GPU backend',
        () async {
          service.dispose();
          service = tableService();
          await service.loadModel(
            '${tempDir.path}/Qwen3-0.6B.litertlm',
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
          );
          debugLiteRtLmAbiOverride = Abi.linuxArm64;
          await expectRefused('gpu', hint: '; load with ComputeDevice.cpu.');
        },
      );
      test('a reload repeats admission', () async {
        service.dispose();
        service = tableService();
        final model = '${tempDir.path}/Qwen3-0.6B.litertlm';
        await service.loadModel(model, params);
        debugLiteRtLmAbiOverride = Abi.linuxX64;
        await service.prepareJsonSchemaChat();
        await service.loadModel(model, params);
        debugLiteRtLmAbiOverride = Abi.macosX64;
        client.createConversationCount = 0;
        await expectRefused('cpu', beforeEngine: false);
      });
    });
    test('missing optional API never admits or starts generation', () async {
      client.jsonSchemaSupport = false;
      await expectLater(
        service.prepareJsonSchemaChat(),
        throwsA(
          isA<LlamaUnsupportedException>()
              .having(
                (error) => error.message,
                'current runtime',
                contains('packaged LiteRT-LM $liteRtLmReleaseTag runtime'),
              )
              .having(
                (error) => error.message,
                'ABI selection',
                contains('default ABI-selecting client'),
              )
              .having(
                (error) => error.message,
                'qualification limits',
                contains('model and platform qualification still applies'),
              ),
        ),
      );
      expect(client.generateCount, 0);
      expect(client.createConversationCount, 0);
    });
    for (final nativeError in <(String, Object Function(String))>[
      ('legacy', StateError.new),
      ('v1', LlamaModelException.new),
    ]) {
      test(
        '${nativeError.$1} provider failure cannot be treated as support',
        () async {
          final context = service.createContext(1, params);
          client.onCreateConversation = () =>
              throw nativeError.$2('/private/model-secret invalid EOS');
          await expectLater(
            service.prepareJsonSchemaChat(),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (e) => e.message,
                'redacted native diagnostic',
                isNot(contains('model-secret')),
              ),
            ),
          );
          expect(client.generateCount, 0);
          client.onCreateConversation = null;
          await service.prepareJsonSchemaChat();
          expect(client.lastJsonSchemaConfig, isTrue);
          client.onCreateConversation = () =>
              throw nativeError.$2('/private/model-secret schema-secret');
          await expectLater(
            service
                .generateJsonSchemaChat(
                  context,
                  const [
                    LlamaChatMessage.fromText(
                      role: LlamaChatRole.user,
                      text: 'p',
                    ),
                  ],
                  const GenerationParams(),
                  jsonSchema: '{"type":"object"}',
                )
                .toList(),
            throwsA(
              isA<LlamaInferenceException>().having(
                (e) => e.message,
                'redacted schema diagnostic',
                isNot(contains('secret')),
              ),
            ),
          );
        },
      );
    }
  });

  group('native JSON Schema families, thinking and finish', () {
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);
    const user = [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'p'),
    ];
    late _FakeLiteRtLmRuntimeClient client;
    late LiteRtLmService service;
    Future<int> load(
      String name, {
      ModelParams modelParams = params,
      bool reasoningChannel = true,
      int? modelType,
      bool reportsUsage = false,
    }) async {
      client = _FakeLiteRtLmRuntimeClient()
        ..jsonSchemaSupport = true
        ..jsonSchemaThinking = true
        ..finishReason = LiteRtLmFinishReason.stop;
      service = LiteRtLmService(
        clientFactory: reportsUsage ? null : () => client,
        runtimeClientFactory: reportsUsage
            ? () => _usageReporting(client)
            : null,
        jsonSchemaQualifiedBackends: () => {'cpu', 'gpu'},
        readBundleFirstChannel: (_) =>
            reasoningChannel ? (name: 'thought', isReasoning: true) : null,
      );
      if (modelType != null) {
        await modelFile.writeAsBytes(_thinkingBundle(modelType: modelType));
      }
      await service.loadModel(
        (await modelFile.copy('${tempDir.path}/$name')).path,
        modelParams,
      );
      return service.createContext(1, modelParams);
    }

    Future<List<List<int>>> generate(
      int context, {
      bool enableThinking = false,
      void Function()? whileRunning,
    }) async {
      final stream = service
          .generateJsonSchemaChat(
            context,
            user,
            const GenerationParams(),
            jsonSchema: '{"type":"object"}',
            enableThinking: enableThinking,
          )
          .toList();
      // The failure cases complete the stream before the caller awaits it.
      stream.ignore();
      await client.generateStarted.future;
      whileRunning?.call();
      await client.generated.close();
      return stream;
    }

    tearDown(() => service.dispose());

    test('Gemma 4 renders its bundle template and may think', () async {
      final context = await load('gemma-4-E2B-it.litertlm');
      await service.prepareJsonSchemaChat();
      expect(client.lastPromptTemplate, isNull);
      expect(client.lastJsonSchemaConfig, isTrue);
      expect(service.supportsJsonSchemaChatThinking, isTrue);
      await generate(
        context,
        enableThinking: true,
        whileRunning: () => client.generated.add('{}'),
      );
      expect(client.lastJsonSchema, '{"type":"object"}');
      expect(client.lastExtraContext?['enable_thinking'], isTrue);
    });

    test('renamed Gemma 4 admits schema-constrained thinking', () async {
      final context = await load('download.litertlm', modelType: 8);
      await service.prepareJsonSchemaChat();
      expect(client.lastPromptTemplate, isNull);
      expect(client.lastJsonSchemaConfig, isTrue);
      expect(service.supportsJsonSchemaChatThinking, isTrue);
      expect(
        await generate(
          context,
          enableThinking: true,
          whileRunning: () => client.generated.add('{}'),
        ),
        [utf8.encode('{}')],
      );
      expect(client.lastPromptTemplate, isNull);
      expect(client.lastJsonSchema, '{"type":"object"}');
      expect(client.lastExtraContext?['enable_thinking'], isTrue);
    });

    test('Gemma 4 thinking is re-admitted after an image turn recreates the '
        'client', () async {
      final context = await load('gemma-4-E2B-it.litertlm');
      await service.prepareJsonSchemaChat();
      _FakeLiteRtLmRuntimeClient fresh() =>
          client = _FakeLiteRtLmRuntimeClient()
            ..jsonSchemaSupport = true
            ..jsonSchemaThinking = true
            ..finishReason = LiteRtLmFinishReason.stop;
      final imageClient = fresh();
      final image = service.generateChat(context, [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            const LlamaTextContent('Describe'),
            LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
          ],
        ),
      ], const GenerationParams(maxTokens: 8)).toList();
      await imageClient.generateStarted.future;
      imageClient.generated.add('A');
      await imageClient.generated.close();
      await image;
      expect(service.supportsJsonSchemaChatThinking, isFalse);
      fresh();
      await generate(
        context,
        enableThinking: true,
        whileRunning: () => client.generated.add('{}'),
      );
      expect(service.supportsJsonSchemaChatThinking, isTrue);
      expect(client.lastExtraContext?['enable_thinking'], isTrue);
    });

    _FakeLiteRtLmRuntimeClient freshSchemaClient() =>
        client = _FakeLiteRtLmRuntimeClient()
          ..jsonSchemaSupport = true
          ..jsonSchemaThinking = true
          ..finishReason = LiteRtLmFinishReason.stop;

    Future<void> runNonDefaultTurn(
      int context,
      List<LlamaChatMessage> messages,
      GenerationParams generation,
    ) async {
      final turn = service.generateChat(context, messages, generation).toList();
      turn.ignore();
      await client.generateStarted.future;
      client.generated.add('A');
      await client.generated.close();
      await turn;
    }

    for (final turn in nonDefaultTurns) {
      test('schema turn after capabilities on the ${turn.mode} engine '
          're-admits the text-only client', () async {
        final context = await load('gemma-4-E2B-it.litertlm');
        final active = client;
        await runNonDefaultTurn(context, turn.messages, turn.params);
        final textClient = freshSchemaClient();

        await service.prepareJsonSchemaChat();
        expect(active.lastJsonSchemaConfig, isTrue);
        expect(textClient.lastSpeculativeDecoding, isNull);
        expect(service.supportsJsonSchemaChatThinking, isTrue);

        expect(
          await generate(
            context,
            enableThinking: true,
            whileRunning: () => textClient.generated.add('{}'),
          ),
          [utf8.encode('{}')],
        );
        expect(textClient.lastSpeculativeDecoding, isFalse);
        expect(textClient.lastVisionBackend, isNull);
        expect(textClient.lastAudioBackend, isNull);
        expect(textClient.lastJsonSchemaConfig, isTrue);
        expect(textClient.lastExtraContext?['enable_thinking'], isTrue);
        expect(service.supportsJsonSchemaChatThinking, isTrue);
      });
    }

    test('Gemma 4 thinking is re-admitted after an audio turn recreates the '
        'client', () async {
      final context = await load('gemma-4-E2B-it.litertlm');
      await service.prepareJsonSchemaChat();
      final turn = nonDefaultTurns.singleWhere((turn) => turn.mode == 'audio');
      final audioClient = freshSchemaClient();
      await runNonDefaultTurn(context, turn.messages, turn.params);
      expect(audioClient.lastAudioBackend, 'cpu');
      expect(service.supportsJsonSchemaChatThinking, isFalse);

      final textClient = freshSchemaClient();
      await generate(
        context,
        enableThinking: true,
        whileRunning: () => textClient.generated.add('{}'),
      );
      expect(service.supportsJsonSchemaChatThinking, isTrue);
      expect(textClient.lastExtraContext?['enable_thinking'], isTrue);
    });

    test('maxTokens 0 ignores a stale finish reason', () async {
      final context = await load('gemma-4-E2B-it.litertlm');
      await service.prepareJsonSchemaChat();
      client.finishReason = LiteRtLmFinishReason.unknown;
      expect(
        await service
            .generateJsonSchemaChat(
              context,
              user,
              const GenerationParams(maxTokens: 0),
              jsonSchema: '{"type":"object"}',
            )
            .toList(),
        isEmpty,
      );
      expect(client.generateCount, 0);
    });

    test('Gemma 4 thinking needs a declared reasoning channel', () async {
      final context = await load(
        'gemma-4-E2B-it.litertlm',
        reasoningChannel: false,
      );
      await service.prepareJsonSchemaChat();
      expect(service.supportsJsonSchemaChatThinking, isFalse);
      await expectLater(
        service
            .generateJsonSchemaChat(
              context,
              user,
              const GenerationParams(),
              jsonSchema: '{"type":"object"}',
              enableThinking: true,
            )
            .toList(),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(client.generateCount, 0);
    });

    test('a runtime that forces thinking off cannot think', () async {
      await load('gemma-4-E2B-it.litertlm');
      client.jsonSchemaThinking = false;
      await service.prepareJsonSchemaChat();
      expect(service.supportsJsonSchemaChatThinking, isFalse);
    });

    test('Qwen3 is admitted without thinking', () async {
      final context = await load('Qwen3-0.6B.litertlm');
      await service.prepareJsonSchemaChat();
      expect(client.lastPromptTemplate, isNotNull);
      expect(service.supportsJsonSchemaChatThinking, isFalse);
      await expectLater(
        service
            .generateJsonSchemaChat(
              context,
              user,
              const GenerationParams(),
              jsonSchema: '{"type":"object"}',
              enableThinking: true,
            )
            .toList(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('Gemma 4'),
          ),
        ),
      );
      expect(client.generateCount, 0);
    });

    for (final name in ['gemma-4-E2B-it.litertlm', 'gemma-3n-E2B.litertlm']) {
      test('refuses $name with an unqualified template', () async {
        await load(
          name,
          modelParams: name.startsWith('gemma-4')
              ? const ModelParams(
                  liteRtLmBackend: LiteRtLmBackendPreference.cpu,
                  chatTemplate: '{{ messages }}',
                )
              : params,
        );
        await expectLater(
          service.prepareJsonSchemaChat(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              contains('Gemma 4 with its bundle template'),
            ),
          ),
        );
        expect(client.createConversationCount, 0);
      });
    }

    test('refuses a runtime without finish reasons', () async {
      await load('Qwen3-0.6B.litertlm');
      client.finishReasons = false;
      await expectLater(
        service.prepareJsonSchemaChat(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('reports length instead of success'),
          ),
        ),
      );
      expect(client.createConversationCount, 0);
    });

    test('a reply cut off at maxTokens reports the token limit', () async {
      final context = await load('Qwen3-0.6B.litertlm');
      client.finishReason = LiteRtLmFinishReason.length;
      expect(
        await generate(
          context,
          whileRunning: () => client.generated.add('{"v": "ab'),
        ),
        [utf8.encode('{"v": "ab')],
      );
      expect(service.lastGenerationLimit, BackendGenerationLimit.maxTokens);
    });

    for (final reason in [
      LiteRtLmFinishReason.unknown,
      LiteRtLmFinishReason.error,
      null,
    ]) {
      test('an unclassified $reason finish is never success', () async {
        final context = await load('Qwen3-0.6B.litertlm', reportsUsage: true);
        client
          ..finishReason = reason
          ..turnUsage = _turnUsage;
        await expectLater(
          generate(context, whileRunning: () => client.generated.add('{')),
          throwsA(
            isA<LlamaInferenceException>().having(
              (e) => e.message,
              'message',
              contains('may be incomplete'),
            ),
          ),
        );
        expect(service.lastGenerationUsage, isNull);
      });
    }

    test('a stop finish records the turn usage', () async {
      final context = await load('Qwen3-0.6B.litertlm', reportsUsage: true);
      client.turnUsage = _turnUsage;
      await generate(context, whileRunning: () => client.generated.add('{}'));
      expect(service.lastGenerationUsage?.promptTokens, 12);
      expect(service.lastGenerationUsage?.completionTokens, 4);
    });

    test('cancelling while the runtime starts generates nothing', () async {
      client = _FakeLiteRtLmRuntimeClient(blockInitialize: true)
        ..jsonSchemaSupport = true
        ..finishReason = LiteRtLmFinishReason.stop
        ..turnUsage = _turnUsage;
      service = LiteRtLmService(
        runtimeClientFactory: () => _usageReporting(client),
        jsonSchemaQualifiedBackends: () => {'cpu', 'gpu'},
      );
      await service.loadModel(
        (await modelFile.copy('${tempDir.path}/Qwen3-0.6B.litertlm')).path,
        params,
      );
      final context = service.createContext(1, params);
      // A generation that wrongly continues past the cancel ends at once;
      // teardown drains the unlistened stream and awaits this close.
      client.generated.add('{}');
      unawaited(client.generated.close());

      final chunks = service
          .generateJsonSchemaChat(
            context,
            user,
            const GenerationParams(),
            jsonSchema: '{"type":"object"}',
          )
          .toList();
      await client.initializeStarted.future;
      service.cancelGeneration();
      client.completeInitialize();

      expect(await chunks, isEmpty);
      expect(client.generateCount, 0);
      expect(service.lastGenerationUsage, isNull);
    });

    for (final (status, expected) in [
      ('INTERNAL (13)', isA<LlamaUnsupportedException>()),
      ('INVALID_ARGUMENT (3)', isA<LlamaInferenceException>()),
    ]) {
      test('a send failure with $status before output is typed', () async {
        final context = await load('Qwen3-0.6B.litertlm');
        await expectLater(
          generate(
            context,
            whileRunning: () => client.generated.addError(
              LiteRtLmSendFailureException(
                'conversation_send_message_stream failed: LiteRT-LM '
                'reported $status: Failed to create LLGuidance constraint: '
                'secret-schema',
              ),
            ),
          ),
          throwsA(
            allOf(
              expected,
              isA<LlamaException>().having(
                (e) => e.message,
                'message',
                isNot(contains('secret-schema')),
              ),
            ),
          ),
        );
      });
    }

    test('an INTERNAL failure after output is an inference failure', () async {
      final context = await load('Qwen3-0.6B.litertlm');
      await expectLater(
        generate(
          context,
          whileRunning: () => client.generated
            ..add('{')
            ..addError(LlamaModelException('INTERNAL (13)')),
        ),
        throwsA(isA<LlamaInferenceException>()),
      );
    });
  });

  group('bundleCapabilities', () {
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);
    late ({bool vision, bool audio, bool speculativeDecoding})? declared;
    late Object? readError;
    late List<String> readPaths;

    setUp(() {
      declared = null;
      readError = null;
      readPaths = <String>[];
    });

    LiteRtLmService newService(_FakeLiteRtLmRuntimeClient client) =>
        LiteRtLmService(
          clientFactory: () => client,
          readBundleCapabilities: (modelPath) {
            readPaths.add(modelPath);
            if (readError case final error?) throw error;
            return declared;
          },
        );

    test(
      'reports the declaration of the loaded bundle once per load',
      () async {
        final service = newService(_FakeLiteRtLmRuntimeClient());
        declared = (vision: true, audio: false, speculativeDecoding: true);
        try {
          expect(service.bundleCapabilities(), isNull);
          expect(readPaths, isEmpty);

          final model = await service.loadModel(modelFile.path, params);
          expect(service.bundleCapabilities(), declared);
          expect(service.bundleCapabilities(), declared);
          expect(readPaths, hasLength(1));
          expect(
            File(readPaths.single).resolveSymbolicLinksSync(),
            modelFile.resolveSymbolicLinksSync(),
          );

          declared = (vision: true, audio: true, speculativeDecoding: false);
          await service.loadModel(modelFile.path, params);
          expect(service.bundleCapabilities(), declared);
          expect(readPaths, hasLength(2));

          service.freeModel(model + 1);
          expect(service.bundleCapabilities(), isNull);
          expect(readPaths, hasLength(2));
        } finally {
          service.dispose();
        }
      },
    );

    test('reports nothing when the runtime cannot tell', () async {
      final service = newService(_FakeLiteRtLmRuntimeClient());
      readError = UnsupportedError('missing symbol');
      try {
        await service.loadModel(modelFile.path, params);
        expect(service.bundleCapabilities(), isNull);
        expect(service.bundleCapabilities(), isNull);
        expect(readPaths, hasLength(1));
      } finally {
        service.dispose();
      }
    });

    Future<List<List<int>>> mediaChat(
      LiteRtLmService service,
      int context,
      LlamaContentPart media,
    ) => service.generateChat(context, [
      LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [const LlamaTextContent('Describe'), media],
      ),
    ], const GenerationParams(maxTokens: 8)).toList();

    Future<void> answer(_FakeLiteRtLmRuntimeClient client) async {
      await client.generateStarted.future;
      client.generated.add('A');
      await client.generated.close();
    }

    Matcher undeclared(String piece) => throwsA(
      isA<UnsupportedError>().having(
        (error) => '${error.message}',
        'message',
        allOf(
          contains('declares no $piece'),
          contains('Runtime error: Bad state: runtime failed'),
        ),
      ),
    );
    final rethrowsRuntimeError = throwsA(
      isA<StateError>().having(
        (error) => error.message,
        'message',
        'runtime failed',
      ),
    );

    for (final (kind, piece) in [
      ('image', 'image encoder'),
      ('audio', 'audio encoder'),
    ]) {
      LlamaContentPart mediaPart() => kind == 'image'
          ? LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3]))
          : LlamaAudioContent(bytes: Uint8List.fromList([4, 5, 6]));

      for (final declaredPresent in <bool?>[true, false, null]) {
        ({bool vision, bool audio, bool speculativeDecoding})? declaration() =>
            declaredPresent == null
            ? null
            : (
                vision: kind == 'image' ? declaredPresent : true,
                audio: kind == 'audio' ? declaredPresent : true,
                speculativeDecoding: true,
              );

        test('$kind input runs whatever the bundle declares '
            '($declaredPresent)', () async {
          final client = _FakeLiteRtLmRuntimeClient();
          final service = newService(client);
          declared = declaration();
          try {
            final model = await service.loadModel(modelFile.path, params);
            final context = service.createContext(model, params);
            final pending = mediaChat(service, context, mediaPart());
            await answer(client);
            expect(await pending, [utf8.encode('A')]);
          } finally {
            service.dispose();
          }
        });

        test('a runtime failure on $kind input is explained only when the '
            'bundle declares no $piece ($declaredPresent)', () async {
          final client = _FakeLiteRtLmRuntimeClient()
            ..onCreateConversation = () => throw StateError('runtime failed');
          final service = newService(client);
          declared = declaration();
          try {
            final model = await service.loadModel(modelFile.path, params);
            final context = service.createContext(model, params);
            await expectLater(
              mediaChat(service, context, mediaPart()),
              declaredPresent == false
                  ? undeclared(piece)
                  : rethrowsRuntimeError,
            );
          } finally {
            service.dispose();
          }
        });
      }
    }

    test('a failure after output started is never explained', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = newService(client);
      declared = (vision: false, audio: false, speculativeDecoding: false);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        final pending = mediaChat(
          service,
          context,
          LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
        );
        final failed = expectLater(pending, rethrowsRuntimeError);
        await client.generateStarted.future;
        client.generated
          ..add('A')
          ..addError(StateError('runtime failed'));
        await client.generated.close();
        await failed;
      } finally {
        service.dispose();
      }
    });

    for (final declaredDrafter in <bool?>[true, false, null]) {
      test('speculative decoding on a bundle declaring a drafter '
          '$declaredDrafter runs, and a runtime failure is explained only '
          'when it declares none', () async {
        for (final fails in [false, true]) {
          final client = _FakeLiteRtLmRuntimeClient(
            initializeError: fails ? StateError('runtime failed') : null,
          );
          final service = newService(client);
          declared = declaredDrafter == null
              ? null
              : (
                  vision: false,
                  audio: false,
                  speculativeDecoding: declaredDrafter,
                );
          try {
            final model = await service.loadModel(modelFile.path, params);
            final context = service.createContext(model, params);
            final pending = service
                .generate(
                  context,
                  'Hello',
                  const GenerationParams(
                    maxTokens: 8,
                    speculativeDecoding: true,
                  ),
                )
                .toList();
            if (!fails) {
              await answer(client);
              await pending;
              expect(client.lastSpeculativeDecoding, isTrue);
              continue;
            }
            await expectLater(
              pending,
              declaredDrafter == false
                  ? undeclared('speculative decoding drafter')
                  : rethrowsRuntimeError,
            );
          } finally {
            service.dispose();
          }
        }
      });
    }

    for (final (name, media, passedThrough) in [
      (
        'an unsupported raw RGB image',
        LlamaImageContent(
          bytes: Uint8List.fromList([1, 2, 3]),
          width: 1,
          height: 1,
        ),
        isA<UnsupportedError>().having(
          (error) => '${error.message}',
          'message',
          allOf(contains('raw RGB'), isNot(contains('declares no'))),
        ),
      ),
      (
        'a missing image file',
        const LlamaImageContent(path: '/missing/llamadart-image.png'),
        isA<ArgumentError>().having(
          (error) => '${error.message}',
          'message',
          contains('image file does not exist'),
        ),
      ),
      (
        'a remote image URL',
        const LlamaImageContent(url: 'https://example.com/image.png'),
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          contains('remote image URLs'),
        ),
      ),
    ]) {
      test('rejecting $name on a bundle that declares no image encoder '
          'passes through unexplained', () async {
        final client = _FakeLiteRtLmRuntimeClient();
        final service = newService(client);
        declared = (vision: false, audio: false, speculativeDecoding: false);
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);
          await expectLater(
            mediaChat(service, context, media),
            throwsA(passedThrough),
          );
        } finally {
          service.dispose();
        }
      });
    }

    test('a speculative chat failure on a bundle that declares no drafter is '
        'explained', () async {
      final client = _FakeLiteRtLmRuntimeClient(
        initializeError: StateError('runtime failed'),
      );
      final service = newService(client);
      declared = (vision: true, audio: true, speculativeDecoding: false);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        await expectLater(
          service.generateChat(
            context,
            [
              const LlamaChatMessage.fromText(
                role: LlamaChatRole.user,
                text: 'Hi',
              ),
            ],
            const GenerationParams(maxTokens: 8, speculativeDecoding: true),
          ).toList(),
          undeclared('speculative decoding drafter'),
        );
      } finally {
        service.dispose();
      }
    });
  });

  group('raw prompt start token', () {
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);
    late _FakeLiteRtLmRuntimeClient client;

    setUp(() => client = _FakeLiteRtLmRuntimeClient());

    /// A tokenizer that puts [start] (the text of token 1) before every
    /// prompt and reads [vocabulary] words, longest first, one token each.
    void tokenizer(String start, Map<String, int> vocabulary) {
      client.onTokenize = (text, addSpecial) {
        final tokens = <int>[if (addSpecial && start.isNotEmpty) 1];
        var rest = text;
        while (rest.isNotEmpty) {
          final word = vocabulary.keys
              .where(rest.startsWith)
              .fold('', (a, b) => b.length > a.length ? b : a);
          if (word.isEmpty) {
            tokens.add(rest.codeUnitAt(0) + 1000);
            rest = rest.substring(1);
          } else {
            tokens.add(vocabulary[word]!);
            rest = rest.substring(word.length);
          }
        }
        return tokens;
      };
      client.onDetokenize = (tokens) =>
          tokens.length == 1 && tokens.single == 1 ? start : '';
    }

    LiteRtLmService? service;
    int? context;

    tearDown(() {
      service?.dispose();
      service = null;
    });

    int? model;

    Future<void> load() async {
      if (service != null) return;
      service = LiteRtLmService(clientFactory: () => client);
      model = await service!.loadModel(modelFile.path, params);
      context = service!.createContext(model!, params);
    }

    Future<List<int>> tokenizeRuntimePrompt(String prompt) async {
      await load();
      return service!.tokenizeRuntimePrompt(model!, prompt);
    }

    Future<String?> send(String prompt) async {
      await load();
      client.resetGenerated().add('ok');
      unawaited(client.generated.close());
      await service!
          .generate(context!, prompt, const GenerationParams(maxTokens: 8))
          .drain<void>();
      return client.lastPrompt;
    }

    test('drops special start-token text the runtime would read as a second '
        'start token', () async {
      tokenizer('<bos>', const {'hi': 50});
      expect(await send('<bos>hi'), 'hi');
      expect(await send('hi<bos>'), 'hi<bos>');
      expect(await send('hi'), 'hi');
    });

    test('drops plain start-token text only when the rest keeps its '
        'tokens', () async {
      tokenizer('None', const {'None': 1, 'hi': 50, 'Nonet': 60, 'he': 61});
      expect(await send('Nonehi'), 'hi');
      expect(await send('Nonethe'), 'Nonethe');
    });

    test('reads the start token again after loading another model', () async {
      tokenizer('None', const {'None': 1, 'hi': 50});
      final second = _FakeLiteRtLmRuntimeClient()
        ..onTokenize = client.onTokenize
        ..onDetokenize = (tokens) => '<bos>';
      final clients = [client, second];
      final service = LiteRtLmService(clientFactory: () => clients.removeAt(0));
      addTearDown(service.dispose);

      Future<String?> sendTo(
        _FakeLiteRtLmRuntimeClient fake,
        int context,
        String prompt,
      ) async {
        fake.resetGenerated().add('ok');
        unawaited(fake.generated.close());
        await service
            .generate(context, prompt, const GenerationParams(maxTokens: 8))
            .drain<void>();
        return fake.lastPrompt;
      }

      var model = await service.loadModel(modelFile.path, params);
      var context = service.createContext(model, params);
      expect(await sendTo(client, context, 'Nonehi'), 'hi');

      model = await service.loadModel(modelFile.path, params);
      context = service.createContext(model, params);
      expect(await sendTo(second, context, 'Nonehi'), 'Nonehi');
      expect(await sendTo(second, context, '<bos>hi'), 'hi');
    });

    test('keeps a prompt when the runtime adds no start token', () async {
      tokenizer('', const {'hi': 50});
      expect(await send('<bos>hi'), '<bos>hi');
    });

    // As Gemma's tokenizer does, read `<bos>` text as three plain tokens.
    const bosText = {'<': 236820, 'bos': 46757, '>': 236813};

    test('counts special start-token text of a runtime prompt as the one '
        'start token prefill adds', () async {
      tokenizer('<bos>', const {...bosText, 'hi': 50});
      expect(await tokenizeRuntimePrompt('<bos>hi'), [1, 50]);
      expect(await tokenizeRuntimePrompt('hi'), [1, 50]);
      expect(await tokenizeRuntimePrompt('hi<bos>'), [
        1,
        50,
        236820,
        46757,
        236813,
      ]);
    });

    test('counts plain start-token text of a runtime prompt once only when '
        'prefill drops it', () async {
      tokenizer('None', const {'None': 1, 'hi': 50, 'Nonet': 60, 'he': 61});
      expect(await tokenizeRuntimePrompt('Nonehi'), [1, 50]);
      expect(await tokenizeRuntimePrompt('Nonethe'), [1, 60, 61]);
    });

    test('counts a runtime prompt as text when the runtime adds no start '
        'token', () async {
      tokenizer('', const {...bosText, 'hi': 50});
      expect(await tokenizeRuntimePrompt('<bos>hi'), [
        236820,
        46757,
        236813,
        50,
      ]);
    });

    for (final (name, start, prompt, reason) in [
      ('an empty prompt', '', '', contains('is empty')),
      (
        'an empty prompt for a runtime with a start token',
        '<bos>',
        '',
        allOf(contains('is empty'), isNot(contains('start token'))),
      ),
      (
        'a prompt that is only the start token',
        '<bos>',
        '<bos>',
        contains("holds only the model's start token"),
      ),
    ]) {
      test('refuses $name before native work', () async {
        tokenizer(start, const {});
        await expectLater(
          send(prompt),
          throwsA(
            isA<LlamaArgumentException>()
                .having((error) => error.name, 'name', 'prompt')
                .having(
                  (error) => error.message,
                  'message',
                  allOf(contains('needs prompt text'), reason),
                ),
          ),
        );
        expect(client.createConversationCount, 0);
        expect(client.generateCount, 0);
      });
    }
  });

  group('bundle template content shape', () {
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);
    const probeParts = [
      {'type': 'text', 'text': liteRtLmContentShapeProbeText},
    ];
    const history = [
      LlamaChatMessage.fromText(
        role: LlamaChatRole.system,
        text: 'Repeat "text": "$liteRtLmContentShapeProbeText" back.',
      ),
      LlamaChatMessage.fromText(
        role: LlamaChatRole.user,
        text: liteRtLmContentShapeProbeText,
      ),
      LlamaChatMessage.fromText(role: LlamaChatRole.assistant, text: 'Done.'),
    ];
    final records = <LlamaLogRecord>[];
    late _FakeLiteRtLmRuntimeClient client;
    late List<String> readPaths;

    setUp(() {
      client = _FakeLiteRtLmRuntimeClient()..rendersMessages = true;
      readPaths = <String>[];
      records.clear();
      LlamaLogger.instance.setLevel(LlamaLogLevel.warn);
      LlamaLogger.instance.setHandler(records.add);
    });

    tearDown(() {
      LlamaLogger.instance.setLevel(LlamaLogLevel.none);
      LlamaLogger.instance.setHandler(null);
    });

    // Renders as a LiteRT-LM v0.18 runtime does: content is a list of parts.
    void renderLikeTheRuntime(String bundleTemplate) {
      client.onRenderMessage = (template) =>
          renderLiteRtLmContent(template ?? bundleTemplate, probeParts);
    }

    LiteRtLmService serviceReading(String? template) => LiteRtLmService(
      clientFactory: () => client,
      readBundleChatTemplate: (path) {
        readPaths.add(path);
        return template;
      },
    );

    Future<void> chat(
      LiteRtLmService service,
      int context, {
      Object? sendError,
    }) async {
      client.resetGenerated();
      if (sendError == null) {
        client.generated.add('Hello');
      } else {
        client.generated.addError(sendError);
      }
      unawaited(client.generated.close());
      await service.generateChat(context, const [
        ...history,
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello'),
      ], const GenerationParams(maxTokens: 64)).drain<void>();
    }

    Future<void> raw(
      LiteRtLmService service,
      int context, {
      Object? sendError,
    }) async {
      client.resetGenerated();
      if (sendError == null) {
        client.generated.add('Hello');
      } else {
        client.generated.addError(sendError);
      }
      unawaited(client.generated.close());
      await service
          .generate(context, 'Hello', const GenerationParams(maxTokens: 64))
          .drain<void>();
    }

    for (final MapEntry(key: shape, value: bundleTemplate)
        in liteRtLmStringContentTemplates.entries) {
      test('adapts a template $shape content', () async {
        renderLikeTheRuntime(bundleTemplate);
        final adapter = liteRtLmTextContentAdapter(bundleTemplate);
        final service = serviceReading(bundleTemplate);
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);

          await chat(service, context);
          expect(client.conversations, [
            (template: null, seeded: false),
            (template: adapter, seeded: false),
            (template: adapter, seeded: true),
          ]);
          expect(readPaths, [modelFile.path]);

          await chat(service, context);
          expect(client.conversations.skip(3), [
            (template: adapter, seeded: true),
          ]);
          expect(client.renderMessageCount, 2);
          expect(readPaths, hasLength(1));
          expect(records, isEmpty);
        } finally {
          service.dispose();
        }
      });
    }

    for (final (name, nativeError) in [
      ('legacy', StateError.new),
      ('C API 1.0', LlamaModelException.new),
    ]) {
      test('adapts a template the $name runtime fails to render', () async {
        final concatenating = liteRtLmStringContentTemplates['concatenating']!;
        client.onRenderMessage = (template) => template == null
            ? throw nativeError(
                'render_message_to_string failed: tried to use + operator '
                'on unsupported types string and sequence',
              )
            : renderLiteRtLmContent(template, probeParts);
        final adapter = liteRtLmTextContentAdapter(concatenating);
        final service = serviceReading(concatenating);
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);

          await chat(service, context);
          expect(client.conversations, [
            (template: null, seeded: false),
            (template: adapter, seeded: false),
            (template: adapter, seeded: true),
          ]);
          expect(records, isEmpty);
        } finally {
          service.dispose();
        }
      });
    }

    test('keeps a template that reads content parts', () async {
      renderLikeTheRuntime(liteRtLmPartsContentTemplate);
      final service = serviceReading(liteRtLmPartsContentTemplate);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await chat(service, context);
        await chat(service, context);
        expect(client.conversations, [
          (template: null, seeded: false),
          (template: null, seeded: true),
          (template: null, seeded: true),
        ]);
        expect(client.renderMessageCount, 1);
        expect(readPaths, isEmpty);
        expect(records, isEmpty);
      } finally {
        service.dispose();
      }
    });

    test('does not probe a runtime that cannot render a message', () async {
      client.rendersMessages = false;
      final service = serviceReading(
        liteRtLmStringContentTemplates['interpolating'],
      );
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await chat(service, context);
        await chat(service, context);
        expect(client.conversations, [
          (template: null, seeded: true),
          (template: null, seeded: true),
        ]);
        expect(readPaths, isEmpty);
        expect(records, isEmpty);
      } finally {
        service.dispose();
      }
    });

    final interpolating = liteRtLmStringContentTemplates['interpolating']!;
    final concatenating = liteRtLmStringContentTemplates['concatenating']!;
    // How each runtime client reports a failed native call.
    final nativeErrors = <(String, Object Function(String))>[
      ('legacy', StateError.new),
      ('C API 1.0', LlamaModelException.new),
    ];
    for (final (name, template, configure) in [
      (
        'a bundle whose template it cannot read',
        null,
        (_FakeLiteRtLmRuntimeClient client) =>
            client.onRenderMessage = (_) =>
                renderLiteRtLmContent(interpolating, probeParts),
      ),
      (
        'a template the adapter does not change',
        interpolating,
        (_FakeLiteRtLmRuntimeClient client) =>
            client.onRenderMessage = (_) =>
                renderLiteRtLmContent(interpolating, probeParts),
      ),
      (
        'a template that drops the text with the adapter too',
        interpolating,
        (_FakeLiteRtLmRuntimeClient client) =>
            client.onRenderMessage = (_) => '<|im_start|>\n<|im_end|>\n',
      ),
      for (final (client, nativeError) in nativeErrors) ...[
        (
          'a template that fails to render with the adapter too ($client)',
          concatenating,
          (_FakeLiteRtLmRuntimeClient client) =>
              client.onRenderMessage = (_) =>
                  throw nativeError('render_message_to_string failed'),
        ),
        (
          'an adapted template the $client runtime rejects',
          interpolating,
          (_FakeLiteRtLmRuntimeClient client) {
            client.onRenderMessage = (_) => '';
            client.onCreateConversation = () {
              if (client.lastPromptTemplate != null) {
                throw nativeError('litert_lm_conversation_create failed');
              }
            };
          },
        ),
      ],
      (
        'a runtime that takes no conversation template',
        interpolating,
        (_FakeLiteRtLmRuntimeClient client) {
          client.onRenderMessage = (_) => '';
          client.onCreateConversation = () {
            if (client.lastPromptTemplate != null) {
              throw LlamaUnsupportedException('no template setter');
            }
          };
        },
      ),
    ]) {
      test('warns once and keeps the bundle template for $name', () async {
        configure(client);
        final service = serviceReading(template);
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);

          await chat(service, context);
          expect(client.conversations.last, (template: null, seeded: true));
          expect(records, hasLength(1));
          expect(records.single.level, LlamaLogLevel.warn);
          expect(records.single.message, contains('could not adapt'));

          final created = client.conversations.length;
          final rendered = client.renderMessageCount;
          await chat(service, context);
          expect(client.conversations.skip(created), [
            (template: null, seeded: true),
          ]);
          expect(client.renderMessageCount, rendered);
          expect(records, hasLength(1));
        } finally {
          service.dispose();
        }
      });
    }

    for (final (clientName, nativeError, typeMatcher)
        in <(String, Object Function(String), Matcher)>[
          ('legacy', StateError.new, isA<StateError>()),
          (
            'v1',
            LiteRtLmSendFailureException.new,
            isA<LiteRtLmSendFailureException>(),
          ),
        ]) {
      test('a failed $clientName chat send names a bundle template it could '
          'not adapt', () async {
        client.onRenderMessage = (_) => throw StateError('render failed');
        final service = serviceReading(null);
        final failure = nativeError('send_message_stream rc=13');
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);

          await expectLater(
            chat(service, context, sendError: failure),
            throwsA(
              allOf(
                typeMatcher,
                isA<Object>().having(
                  _nativeMessage,
                  'message',
                  allOf(
                    startsWith('send_message_stream rc=13 '),
                    contains('chat template of this bundle'),
                    contains('list of {"type": "text", "text": ...} parts'),
                  ),
                ),
              ),
            ),
          );
        } finally {
          service.dispose();
        }
      });
    }

    test('a v1 send failure keeps its details when it gets the note', () async {
      client.onRenderMessage = (_) => throw StateError('render failed');
      final service = serviceReading(null);
      const details = {'status': 13};
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await expectLater(
          chat(
            service,
            context,
            sendError: LiteRtLmSendFailureException('send failed', details),
          ),
          throwsA(
            isA<LiteRtLmSendFailureException>()
                .having((e) => e.details, 'details', details)
                .having(
                  (e) => e.message,
                  'message',
                  contains('chat template of this bundle'),
                ),
          ),
        );
      } finally {
        service.dispose();
      }
    });

    test('a v1 stream failure before output gets no template note', () async {
      client.onRenderMessage = (_) => throw StateError('render failed');
      final service = serviceReading(null);
      final failure = LlamaModelException(
        'C API 1.0 stream failed: INVALID_ARGUMENT: Input token ids are too '
        'long',
      );
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await expectLater(
          chat(service, context, sendError: failure),
          throwsA(same(failure)),
        );
      } finally {
        service.dispose();
      }
    });

    test('a chat send failing with another Llama exception stays as it '
        'is', () async {
      client.onRenderMessage = (_) => throw StateError('render failed');
      final service = serviceReading(null);
      final failure = LlamaStateException('engine disposed');
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await expectLater(
          chat(service, context, sendError: failure),
          throwsA(same(failure)),
        );
      } finally {
        service.dispose();
      }
    });

    test('a failed raw send does not name a bundle template it does not '
        'use', () async {
      client.onRenderMessage = (_) => throw StateError('render failed');
      final service = serviceReading(null);
      final failure = StateError('send_message_stream rc=13');
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        await chat(service, context);
        expect(records.single.message, contains('could not adapt'));

        await expectLater(
          raw(service, context, sendError: failure),
          throwsA(same(failure)),
        );
      } finally {
        service.dispose();
      }
    });

    test('raw generation sends the prompt unchanged, without the bundle '
        'template or its probe', () async {
      renderLikeTheRuntime(interpolating);
      final service = serviceReading(interpolating);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        const prompt =
            '<|im_start|>user\nHello<|im_end|>\n<|im_start|>assistant\n';
        client.resetGenerated().add('Hi');
        unawaited(client.generated.close());

        await service
            .generate(context, prompt, const GenerationParams(maxTokens: 8))
            .drain<void>();

        expect(client.conversations, [
          (template: liteRtLmRawPromptTemplate, seeded: false),
        ]);
        expect(client.lastPrompt, prompt);
        expect(client.renderMessageCount, 0);
        expect(readPaths, isEmpty);

        await chat(service, context);
        expect(client.conversations.skip(1), [
          (template: null, seeded: false),
          (template: liteRtLmTextContentAdapter(interpolating), seeded: false),
          (template: liteRtLmTextContentAdapter(interpolating), seeded: true),
        ]);
      } finally {
        service.dispose();
      }
    });

    test('a state failure creating the adapted template propagates without '
        'a cannot-adapt warning', () async {
      final failure = LlamaStateException('engine is not ready');
      client.onRenderMessage = (_) => '';
      client.onCreateConversation = () {
        if (client.lastPromptTemplate != null) throw failure;
      };
      final service = serviceReading(interpolating);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await expectLater(chat(service, context), throwsA(same(failure)));
        expect(
          records.where((record) => record.message.contains('could not adapt')),
          isEmpty,
        );
      } finally {
        service.dispose();
      }
    });

    test('raw generation keeps a runtime refusal of its template', () async {
      final refusal = LlamaUnsupportedException('no template setter');
      client.onCreateConversation = () {
        if (client.lastPromptTemplate != null) throw refusal;
      };
      final service = serviceReading(null);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await expectLater(
          service
              .generate(context, 'Hello', const GenerationParams(maxTokens: 8))
              .drain<void>(),
          throwsA(same(refusal)),
        );
        expect(client.generateCount, 0);
      } finally {
        service.dispose();
      }
    });

    for (final (name, send) in [('chat', chat), ('raw', raw)]) {
      test('a failed $name send stays as it is for a template that reads '
          'content', () async {
        final service = serviceReading(liteRtLmPartsContentTemplate);
        final failure = StateError('send_message_stream rc=13');
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);

          await expectLater(
            send(service, context, sendError: failure),
            throwsA(same(failure)),
          );
        } finally {
          service.dispose();
        }
      });
    }

    test('a send that fails after output keeps its error', () async {
      client.onRenderMessage = (_) => throw StateError('render failed');
      final service = serviceReading(null);
      final failure = StateError('send_message_stream rc=13');
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        client.resetGenerated()
          ..add('Hello')
          ..addError(failure);
        unawaited(client.generated.close());

        await expectLater(
          service
              .generate(context, 'Hello', const GenerationParams(maxTokens: 8))
              .drain<void>(),
          throwsA(same(failure)),
        );
      } finally {
        service.dispose();
      }
    });

    test('does not decide when the probe conversation cannot be '
        'created', () async {
      renderLikeTheRuntime(interpolating);
      final adapter = liteRtLmTextContentAdapter(interpolating);
      final service = serviceReading(interpolating);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        client.onCreateConversation = () =>
            throw StateError('litert_lm_conversation_create returned null');

        await expectLater(chat(service, context), throwsStateError);
        expect(
          records.where((record) => record.message.contains('adapt')),
          isEmpty,
        );

        client.onCreateConversation = null;
        await chat(service, context);
        expect(client.conversations.last, (template: adapter, seeded: true));
      } finally {
        service.dispose();
      }
    });

    test('does not decide when the probe render fails for another '
        'reason', () async {
      final disposed = LlamaStateException('C API 1.0 adapter is disposed.');
      final adapter = liteRtLmTextContentAdapter(interpolating);
      client.onRenderMessage = (_) => throw disposed;
      final service = serviceReading(interpolating);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await expectLater(chat(service, context), throwsA(same(disposed)));
        expect(
          records.where((record) => record.message.contains('adapt')),
          isEmpty,
        );

        renderLikeTheRuntime(interpolating);
        await chat(service, context);
        expect(client.conversations.last, (template: adapter, seeded: true));
      } finally {
        service.dispose();
      }
    });

    test('probes each loaded model', () async {
      renderLikeTheRuntime(interpolating);
      final service = serviceReading(interpolating);
      final other = File('${tempDir.path}/other.litertlm');
      await other.writeAsString('fake model');
      try {
        var model = await service.loadModel(modelFile.path, params);
        await chat(service, service.createContext(model, params));
        expect(
          client.lastPromptTemplate,
          liteRtLmTextContentAdapter(interpolating),
        );

        client = _FakeLiteRtLmRuntimeClient()..rendersMessages = true;
        model = await service.loadModel(other.path, params);
        await chat(service, service.createContext(model, params));
        expect(client.conversations, [
          (template: null, seeded: false),
          (template: null, seeded: true),
        ]);
        expect(client.renderMessageCount, 1);
      } finally {
        service.dispose();
      }
    });

    test('leaves a conversation that overrides the template alone', () async {
      renderLikeTheRuntime(interpolating);
      final service = serviceReading(interpolating);
      final file = File('${tempDir.path}/Qwen3-0.6B.litertlm');
      await file.writeAsString('fake model');
      try {
        final model = await service.loadModel(file.path, params);
        await chat(service, service.createContext(model, params));
        expect(
          client.conversations.single.template,
          contains('enable_thinking'),
        );
        expect(client.renderMessageCount, 0);
        expect(readPaths, isEmpty);
      } finally {
        service.dispose();
      }
    });
  });

  for (final name in ['gemma-3-1b-it', 'gemma-3n-e2b-it']) {
    test('$name counts tool output as text in its bundle template', () async {
      // Gemma 3 templates read the text part emitted by Gemma3DataProcessor.
      const embedded =
          '{% for message in messages %}'
          "{% if message.role == 'tool' %}<tool_outputs>{% endif %}"
          '{% for part in message.content %}'
          "{% if part.type == 'text' %}{{ part.text }}{% endif %}"
          '{% endfor %}'
          "{% if message.role == 'tool' %}</tool_outputs>{% endif %}"
          '{% endfor %}';
      final file = File('${tempDir.path}/$name.litertlm');
      await file.writeAsBytes(_thinkingBundle(modelType: 1));
      final service = LiteRtLmService(
        clientFactory: _FakeLiteRtLmRuntimeClient.new,
        readBundleChatTemplate: (_) => embedded,
      );
      addTearDown(service.dispose);
      final model = await service.loadModel(
        file.path,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu),
      );
      final metadata = service.getMetadata(model);
      final rendered = await ChatTemplateRenderer.render(
        loadMetadata: () async => metadata,
        tokenize: (_, {bool addSpecial = true}) async => const [],
        messages: const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Weather?'),
          LlamaChatMessage.withContent(
            role: LlamaChatRole.tool,
            content: [
              LlamaToolResultContent(name: 'get_weather', result: 'sunny'),
            ],
          ),
        ],
        renderRuntimePrompt: true,
      );

      expect(rendered.prompt, 'Weather?<tool_outputs>sunny</tool_outputs>');
      expect(metadata, isNot(contains(runtimeToolPartsMetadataKey)));
    });
  }

  group('FunctionGemma metadata routing', () {
    for (final (name, modelType, family) in const [
      ('tiny_garden.litertlm', 3, 'functiongemma'),
      ('gemma-3-270m.litertlm', 3, 'functiongemma'),
      ('gemma-3n-e2b.litertlm', 3, 'functiongemma'),
      ('tiny_garden.litertlm', 4, null),
      ('gemma-3-270m.litertlm', 4, 'gemma'),
      ('gemma-2-2b.litertlm', null, 'gemma'),
      ('gemma-3n-e2b.litertlm', null, 'gemma3n'),
    ]) {
      test('$name with type $modelType uses $family', () async {
        final file = File('${tempDir.path}/$name');
        await file.writeAsBytes(_thinkingBundle(modelType: modelType));
        final service = LiteRtLmService(
          clientFactory: _FakeLiteRtLmRuntimeClient.new,
        );
        addTearDown(service.dispose);
        final model = await service.loadModel(
          file.path,
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu),
        );

        final metadata = service.getMetadata(model);
        final expected = family == null
            ? null
            : kLiteRtLmChatTemplates.singleWhere((item) => item.id == family);
        expect(metadata['tokenizer.chat_template'], expected?.template);
        expect(metadata['tokenizer.ggml.bos_token'], expected?.bosToken);
        expect(metadata['tokenizer.ggml.eos_token'], expected?.eosToken);
        expect(metadata, isNot(contains(parsingChatTemplateMetadataKey)));
      });
    }
  });

  group('renamed Gemma 4 routing', () {
    const params = ModelParams(device: ComputeDevice.cpu);
    const embedded = 'BUNDLE: {{ messages }}';
    final gemma4 = kLiteRtLmChatTemplates.singleWhere(
      (item) => item.id == 'gemma4',
    );

    test('keeps the native template and exposes Gemma 4 parsing and '
        'tool accounting', () async {
      await modelFile.writeAsBytes(
        _thinkingBundle(modelType: 8, template: embedded),
      );
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      addTearDown(service.dispose);
      final model = await service.loadModel(modelFile.path, params);
      final context = service.createContext(model, params);
      final metadata = service.getMetadata(model);
      expect(metadata['tokenizer.chat_template'], embedded);
      expect(metadata[parsingChatTemplateMetadataKey], gemma4.template);
      expect(metadata['tokenizer.ggml.bos_token'], '<bos>');
      expect(metadata['tokenizer.ggml.eos_token'], '<turn|>');
      expect(metadata[runtimeToolPartsMetadataKey], 'true');

      final pending = service
          .generateChat(
            context,
            const [
              LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
            ],
            const GenerationParams(maxTokens: 8),
            enableThinking: true,
          )
          .toList();
      await Future.any([client.generateStarted.future, pending]);
      client.generated.add('Hello');
      await client.generated.close();
      expect(await pending, [utf8.encode('Hello')]);
      expect(client.lastPromptTemplate, isNull);
    });

    for (final name in ['medgemma-2-e4b-it', 'gemma-3n-probe']) {
      test('declared Gemma 4 overrides the $name filename', () async {
        final file = File('${tempDir.path}/$name.litertlm');
        await file.writeAsBytes(
          _thinkingBundle(modelType: 8, template: embedded),
        );
        final service = LiteRtLmService();
        addTearDown(service.dispose);
        final model = await service.loadModel(file.path, params);
        final metadata = service.getMetadata(model);

        expect(metadata['tokenizer.ggml.eos_token'], '<turn|>');
        expect(metadata['tokenizer.chat_template'], embedded);
        expect(metadata[parsingChatTemplateMetadataKey], gemma4.template);
        expect(metadata[runtimeToolPartsMetadataKey], 'true');
      });
    }

    for (final (name, modelType) in [
      ('gemma-2-2b-it', 1),
      ('gemma-3-1b-it', 1),
      ('medgemma-2-e4b-it', null),
    ]) {
      test(
        '$name keeps its filename route with model type $modelType',
        () async {
          final file = File('${tempDir.path}/$name.litertlm');
          await file.writeAsBytes(
            _thinkingBundle(modelType: modelType, template: embedded),
          );
          final service = LiteRtLmService();
          addTearDown(service.dispose);
          final model = await service.loadModel(file.path, params);
          final metadata = service.getMetadata(model);

          expect(metadata['tokenizer.ggml.eos_token'], '<end_of_turn>');
          expect(metadata, isNot(contains(runtimeToolPartsMetadataKey)));
        },
      );
    }

    test('a Qwen3 filename precedes Gemma 4 metadata', () async {
      final qwen3 = kLiteRtLmChatTemplates.singleWhere(
        (item) => item.id == 'qwen3',
      );
      final file = File('${tempDir.path}/Qwen3-0.6B.litertlm');
      await file.writeAsBytes(_thinkingBundle(modelType: 8));
      final service = LiteRtLmService();
      addTearDown(service.dispose);
      final model = await service.loadModel(file.path, params);
      final metadata = service.getMetadata(model);
      expect(metadata['tokenizer.chat_template'], qwen3.template);
      expect(metadata, isNot(contains(runtimeToolPartsMetadataKey)));
    });

    test('a Gemma 4 filename follows a declared Qwen3 family', () async {
      final qwen3 = kLiteRtLmChatTemplates.singleWhere(
        (item) => item.id == 'qwen3',
      );
      final file = File('${tempDir.path}/gemma-4-probe.litertlm');
      await file.writeAsBytes(
        _thinkingBundle(modelType: 5, template: embedded),
      );
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      addTearDown(service.dispose);
      final model = await service.loadModel(file.path, params);
      final context = service.createContext(model, params);
      final metadata = service.getMetadata(model);
      final pending = service
          .generateChat(
            context,
            const [
              LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
            ],
            const GenerationParams(maxTokens: 8),
            enableThinking: false,
          )
          .toList();
      await Future.any([client.generateStarted.future, pending]);
      client.generated.add('Hello');
      await client.generated.close();

      expect(await pending, [utf8.encode('Hello')]);
      expect(client.lastPromptTemplate, qwen3.template);
      expect(metadata['tokenizer.chat_template'], qwen3.template);
      expect(metadata['tokenizer.ggml.eos_token'], qwen3.eosToken);
      expect(metadata, isNot(contains(runtimeToolPartsMetadataKey)));
    });

    for (final (label, modelType, thinking, content) in [
      ('Qwen3 thinking', 5, 'Reasoning.', '4'),
      ('plain content', 4, '', 'Reasoning.4'),
    ]) {
      test('a vetoed Gemma 4 filename streams $label', () async {
        const messages = [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
        ];
        final qwen3 = kLiteRtLmChatTemplates.singleWhere(
          (item) => item.id == 'qwen3',
        );
        final file = File('${tempDir.path}/gemma-4-probe.litertlm');
        await file.writeAsBytes(
          _thinkingBundle(modelType: modelType, template: qwen3.template),
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        addTearDown(service.dispose);
        final model = await service.loadModel(file.path, params);
        final context = service.createContext(model, params);
        final template = await ChatTemplateRenderer.render(
          loadMetadata: () async => service.getMetadata(model),
          tokenize: (_, {bool addSpecial = true}) async => const [],
          messages: messages,
        );
        final pending = ChatCompletionStreamParser.parse(
          tokenStream: const Utf8Decoder().bind(
            service.generateChat(
              context,
              messages,
              const GenerationParams(maxTokens: 8),
              enableThinking: true,
            ),
          ),
          templateResult: template,
          parseToolCallsEnabled: false,
          enableThinking: true,
          modelName: 'gemma-4-probe',
          completionId: 'renamed-bundle',
        ).toList();
        await Future.any([client.generateStarted.future, pending]);
        final assembler = client.responseChannelAssembler;
        client.generated.add(
          assembler.add('{"channels":{"thought":"Reasoning."}}'),
        );
        client.generated.add(
          assembler.add('{"content":[{"type":"text","text":"4"}]}'),
        );
        await client.generated.close();
        final chunks = await pending;
        final deltas = chunks.map((chunk) => chunk.choices.single.delta);

        expect(
          (
            deltas.map((delta) => delta.thinking ?? '').join(),
            deltas.map((delta) => delta.content ?? '').join(),
          ),
          (thinking, content),
        );
      });
    }

    for (final modelType in [2, 3, 4, 7, 9, 11, 12, 13]) {
      test('a Gemma 4 filename falls back for model type $modelType', () async {
        final file = File('${tempDir.path}/gemma-4-probe.litertlm');
        await file.writeAsBytes(
          _thinkingBundle(modelType: modelType, template: embedded),
        );
        final client = _FakeLiteRtLmRuntimeClient()
          ..jsonSchemaSupport = true
          ..jsonSchemaThinking = true
          ..finishReason = LiteRtLmFinishReason.stop;
        final service = LiteRtLmService(
          clientFactory: () => client,
          jsonSchemaQualifiedBackends: () => {'cpu'},
        );
        addTearDown(service.dispose);
        final model = await service.loadModel(file.path, params);
        final metadata = service.getMetadata(model);

        expect(metadata, isNot(contains('tokenizer.chat_template')));
        expect(metadata, isNot(contains('tokenizer.ggml.eos_token')));
        expect(metadata, isNot(contains(runtimeToolPartsMetadataKey)));
        await expectLater(
          service.prepareJsonSchemaChat(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'model-family qualification',
              contains('other model families are unqualified'),
            ),
          ),
        );
      });
    }

    for (final (label, modelType, malformed) in [
      ('generic', 1, false),
      ('Gemma 4', 8, false),
      ('absent', null, false),
      ('unknown', 31, false),
      ('malformed', 5, true),
    ]) {
      test(
        'a Gemma 4 filename remains effective with $label metadata',
        () async {
          final file = File('${tempDir.path}/gemma-4-probe.litertlm');
          await file.writeAsBytes(
            _thinkingBundle(
              modelType: modelType,
              template: embedded,
              malformedModelType: malformed,
            ),
          );
          final service = LiteRtLmService();
          addTearDown(service.dispose);
          final model = await service.loadModel(file.path, params);
          final metadata = service.getMetadata(model);

          expect(metadata['tokenizer.chat_template'], embedded);
          expect(metadata[parsingChatTemplateMetadataKey], gemma4.template);
          expect(metadata['tokenizer.ggml.eos_token'], '<turn|>');
          expect(metadata[runtimeToolPartsMetadataKey], 'true');
        },
      );
    }

    test('forgets Gemma 4 metadata on reload and free', () async {
      await modelFile.writeAsBytes(_thinkingBundle(modelType: 8));
      final service = LiteRtLmService();
      addTearDown(service.dispose);
      var model = await service.loadModel(modelFile.path, params);
      expect(
        service.getMetadata(model)['tokenizer.chat_template'],
        gemma4.template,
      );

      await modelFile.writeAsBytes(
        _thinkingBundle(template: '{{ messages[0].content }}'),
      );
      model = await service.loadModel(modelFile.path, params);
      expect(
        service.getMetadata(model),
        isNot(contains('tokenizer.chat_template')),
      );

      await modelFile.writeAsBytes(_thinkingBundle(modelType: 8));
      model = await service.loadModel(modelFile.path, params);
      expect(
        service.getMetadata(model)['tokenizer.chat_template'],
        gemma4.template,
      );

      service.freeModel(model);
      await modelFile.writeAsBytes(_thinkingBundle(modelType: 1));
      model = await service.loadModel(modelFile.path, params);
      final metadata = service.getMetadata(model);
      expect(metadata, isNot(contains('tokenizer.chat_template')));
      expect(metadata, isNot(contains(runtimeToolPartsMetadataKey)));
    });
  });

  group('renamed Qwen3 thinking', () {
    final qwen3 = kLiteRtLmChatTemplates.singleWhere(
      (item) => item.id == 'qwen3',
    );
    Future<String?> generate(
      LiteRtLmService service,
      _FakeLiteRtLmRuntimeClient client,
      int context, {
      LlamaContentPart? media,
    }) async {
      final pending = service
          .generateChat(
            context,
            [
              LlamaChatMessage.withContent(
                role: LlamaChatRole.user,
                content: [const LlamaTextContent('Hello'), ?media],
              ),
            ],
            const GenerationParams(maxTokens: 64),
            enableThinking: false,
          )
          .toList();
      await Future.any([client.generateStarted.future, pending]);
      client.generated.add('Hello');
      await client.generated.close();
      expect(await pending, [utf8.encode('Hello')]);
      return client.lastPromptTemplate;
    }

    for (final fromOverride in [false, true]) {
      final source = fromOverride ? 'ModelParams.chatTemplate' : 'bundle';
      test(
        'canonical Qwen3 template from $source precedes Gemma 4 metadata',
        () async {
          final canonical = api.liteRtLmQwen3ChatTemplate;
          await modelFile.writeAsBytes(
            _thinkingBundle(
              modelType: 8,
              template: fromOverride ? '{{ messages }}' : canonical,
            ),
          );
          final client = _FakeLiteRtLmRuntimeClient();
          final service = LiteRtLmService(clientFactory: () => client);
          addTearDown(service.dispose);
          final params = ModelParams(
            device: ComputeDevice.cpu,
            chatTemplate: fromOverride ? canonical : null,
          );
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);

          expect(await generate(service, client, context), canonical);
        },
      );
    }

    for (final name in ['download', 'qwen.litertlm', 'Qwen3-0.6B.litertlm']) {
      for (final setter in [false, true]) {
        test('public Qwen3 override $name setter=$setter', () async {
          final file = File('${tempDir.path}/$name');
          // Legacy bundles have no model-type or Jinja metadata (fields 6/7).
          final legacy = Uint8List.fromList([
            ..._thinkingBundle(modelType: 5).take(136),
            0x28, 0x80, 0x20, // max_num_tokens = 4096 (field 5 only).
          ]);
          ByteData.sublistView(
            legacy,
          ).setUint64(108, legacy.length, Endian.little);
          await file.writeAsBytes(legacy);
          expect(readLiteRtLmBundleMetadata(file.path)?.isQwen3, isFalse);
          expect(readLiteRtLmBundleMetadata(file.path)?.chatTemplate, isNull);
          final client = _FakeLiteRtLmRuntimeClient();
          if (!setter) {
            client.onCreateConversation = () {
              if (client.lastPromptTemplate != null) {
                throw LlamaUnsupportedException('no template setter');
              }
            };
          }
          final service = LiteRtLmService(clientFactory: () => client);
          final params = ModelParams(
            device: ComputeDevice.cpu,
            chatTemplate: api.liteRtLmQwen3ChatTemplate,
          );
          try {
            final model = await service.loadModel(file.path, params);
            final context = service.createContext(model, params);
            if (!setter) {
              await expectLater(
                service
                    .generateChat(
                      context,
                      const [
                        LlamaChatMessage.fromText(
                          role: LlamaChatRole.user,
                          text: 'Hello',
                        ),
                      ],
                      const GenerationParams(maxTokens: 64),
                      enableThinking: false,
                    )
                    .toList(),
                throwsA(isA<LlamaUnsupportedException>()),
              );
              return;
            }
            expect(
              await generate(service, client, context),
              api.liteRtLmQwen3ChatTemplate,
            );
            expect(client.lastExtraContext?['enable_thinking'], isFalse);
            final rendered = Template(client.lastPromptTemplate!).render({
              'messages': [
                {
                  'role': 'user',
                  'content': [
                    {'type': 'text', 'text': 'Hello'},
                  ],
                },
              ],
              'add_generation_prompt': true,
              ...client.lastExtraContext!,
            });
            expect(rendered, endsWith('<think>\n\n</think>\n\n'));
            expect(
              service.getMetadata(model)['tokenizer.chat_template'],
              api.liteRtLmQwen3ChatTemplate,
            );
          } finally {
            service.dispose();
          }
        });
      }
    }

    for (final name in [
      'Phi-4-mini',
      'Llama-3.2-1B',
      'DeepSeek-R1-Distill-Qwen',
      'renamed-gemma-3n',
      'download', // Renamed Gemma 3n with no family hint in the filename.
      'Qwen2.5-0.5B',
    ]) {
      for (final override in [null, '{{ messages[0].content }}', '']) {
        test('main native routing $name override=$override', () async {
          final file = File('${tempDir.path}/$name.litertlm');
          await file.writeAsBytes(_thinkingBundle(modelType: 1));
          final client = _FakeLiteRtLmRuntimeClient()
            ..rendersMessages = true
            ..onRenderMessage = (_) => liteRtLmContentShapeProbeText;
          final service = LiteRtLmService(clientFactory: () => client);
          final params = ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            chatTemplate: override,
          );
          try {
            final model = await service.loadModel(file.path, params);
            expect(
              await generate(
                service,
                client,
                service.createContext(model, params),
              ),
              isNull,
            );
            expect(client.renderMessageCount, 1);
            expect(client.conversations, [
              (template: null, seeded: false),
              (template: null, seeded: true),
            ]);
            if (override != null) {
              expect(
                service.getMetadata(model)['tokenizer.chat_template'],
                override,
              );
            }
          } finally {
            service.dispose();
          }
        });
      }
    }

    for (final fixture in [
      'test/fixtures/templates/Qwen3_5-0_8B.jinja',
      'test/fixtures/llama_cpp_templates/Qwen-QwQ-32B.jinja',
    ]) {
      test('does not replace the embedded family template $fixture', () async {
        await modelFile.writeAsBytes(
          _thinkingBundle(
            modelType: 1,
            template: File(fixture).readAsStringSync(),
          ),
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        const params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        );
        try {
          final model = await service.loadModel(modelFile.path, params);
          expect(
            service.getMetadata(model),
            isNot(contains('tokenizer.chat_template')),
          );
          expect(
            await generate(
              service,
              client,
              service.createContext(model, params),
            ),
            isNull,
          );
        } finally {
          service.dispose();
        }
      });
    }

    test(
      'a detected bundle uses the explicit override before its template',
      () async {
        await modelFile.writeAsBytes(
          _thinkingBundle(modelType: 5, template: qwen3.template),
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        const custom = '{{ enable_thinking }} custom';
        const params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          chatTemplate: custom,
        );
        try {
          final model = await service.loadModel(modelFile.path, params);
          expect(
            await generate(
              service,
              client,
              service.createContext(model, params),
            ),
            custom,
          );
          expect(service.getMetadata(model)['tokenizer.chat_template'], custom);
        } finally {
          service.dispose();
        }
      },
    );

    test(
      'canonical override identifies a bundle despite a different embedded template',
      () async {
        await modelFile.writeAsBytes(
          _thinkingBundle(modelType: 1, template: '{{ messages }}'),
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        final custom = '  \n${qwen3.template}';
        final params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          chatTemplate: custom,
        );
        try {
          final model = await service.loadModel(modelFile.path, params);
          expect(
            await generate(
              service,
              client,
              service.createContext(model, params),
            ),
            custom,
          );
        } finally {
          service.dispose();
        }
      },
    );

    test('generic override keeps the bundle content adapter', () async {
      const embedded = '{{ messages[0].content }}';
      final adapted = liteRtLmTextContentAdapter(embedded);
      final client = _FakeLiteRtLmRuntimeClient()
        ..rendersMessages = true
        ..onRenderMessage = (template) =>
            renderLiteRtLmContent(template ?? embedded, [
              {'type': 'text', 'text': liteRtLmContentShapeProbeText},
            ]);
      final service = LiteRtLmService(
        clientFactory: () => client,
        readBundleChatTemplate: (_) => embedded,
      );
      const params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        chatTemplate: 'user override',
      );
      try {
        final model = await service.loadModel(modelFile.path, params);
        expect(
          await generate(service, client, service.createContext(model, params)),
          adapted,
        );
        expect(client.renderMessageCount, 2);
        expect(service.getMetadata(model), {
          'general.architecture': 'litert-lm',
          'general.file_type': 'litertlm',
          'general.name': 'model.litertlm',
          'llm.context_length': '${params.contextSize}',
          'tokenizer.chat_template': embedded,
          parsingChatTemplateMetadataKey: 'user override',
        });
      } finally {
        service.dispose();
      }
    });

    group('reports the template the runtime renders', () {
      const embedded = '{{ messages[0].content }} EMBEDDED';
      final cases = <(String, String?, String?, bool)>[
        // (bundle file, ModelParams.chatTemplate, embedded template, tool parts)
        ('Qwen3.5-0.8B_int8.litertlm', null, embedded, false),
        ('Qwen3.5-0.8B-VL_int8.litertlm', null, embedded, false),
        ('gemma-4-E2B-it.litertlm', null, embedded, true),
        ('gemma-4-E2B-it.litertlm', null, null, false),
        ('Qwen2.5-1.5B-Instruct.litertlm', null, embedded, false),
        ('gemma-4-E2B-it.litertlm', 'user override', embedded, true),
        ('Phi-4-mini.litertlm', 'user override', embedded, false),
        ('Qwen3-0.6B.litertlm', null, embedded, false),
        ('Qwen3-0.6B.litertlm', 'user override', embedded, false),
        ('Qwen3.5-0.8B_int8.litertlm', null, null, false),
        ('Phi-4-mini.litertlm', null, embedded, false),
      ];
      for (final (name, override, bundleTemplate, toolParts) in cases) {
        test(
          '$name override=$override embedded=${bundleTemplate != null}',
          () async {
            final file = File('${tempDir.path}/$name');
            await file.writeAsBytes(_thinkingBundle(modelType: 1));
            final service = LiteRtLmService(
              clientFactory: _FakeLiteRtLmRuntimeClient.new,
              readBundleChatTemplate: (_) => bundleTemplate,
            );
            try {
              final model = await service.loadModel(
                file.path,
                ModelParams(
                  liteRtLmBackend: LiteRtLmBackendPreference.cpu,
                  chatTemplate: override,
                ),
              );
              final family = kLiteRtLmChatTemplates
                  .where(
                    (template) => template.matches(
                      name.toLowerCase().replaceAll('_', '-'),
                    ),
                  )
                  .firstOrNull;
              final parsing = override ?? family?.template;
              final rendersParsingTemplate = name.startsWith('Qwen3-');
              final runtime = parsing == null || rendersParsingTemplate
                  ? parsing
                  : bundleTemplate ?? parsing;
              final metadata = service.getMetadata(model);
              expect(metadata['tokenizer.chat_template'], runtime);
              expect(
                metadata[parsingChatTemplateMetadataKey],
                runtime == parsing ? isNull : parsing,
              );
              expect(
                metadata[runtimeToolPartsMetadataKey],
                toolParts ? 'true' : isNull,
              );
              expect(metadata['tokenizer.ggml.eos_token'], family?.eosToken);
            } finally {
              service.dispose();
            }
          },
        );
      }
    });

    test(
      'JSON Schema chat follows the Qwen3 text routing of generation',
      () async {
        final file = File('${tempDir.path}/Qwen3.5-0.8B_int8.litertlm');
        await file.writeAsBytes(
          _thinkingBundle(modelType: 5, template: qwen3.template),
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(
          clientFactory: () => client,
          jsonSchemaQualifiedBackends: () => {'cpu', 'gpu'},
        );
        try {
          await service.loadModel(
            file.path,
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu),
          );
          await expectLater(
            service.prepareJsonSchemaChat(),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('Qwen3 with its canonical text template'),
              ),
            ),
          );
        } finally {
          service.dispose();
        }
      },
    );

    test('detected Qwen3 reports a missing native template setter', () async {
      await modelFile.writeAsBytes(_thinkingBundle(modelType: 5));
      final client = _FakeLiteRtLmRuntimeClient();
      client.onCreateConversation = () {
        if (client.lastPromptTemplate != null) {
          throw LlamaUnsupportedException('no template setter');
        }
      };
      final service = LiteRtLmService(clientFactory: () => client);
      const params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
      );
      try {
        final model = await service.loadModel(modelFile.path, params);
        await expectLater(
          generate(service, client, service.createContext(model, params)),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      } finally {
        service.dispose();
      }
    });

    for (final custom in ["{{ enable_thinking }}", '']) {
      test('explicit override is forwarded verbatim: "$custom"', () async {
        await modelFile.writeAsBytes(_thinkingBundle(modelType: 5));
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        final params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          chatTemplate: custom,
        );
        try {
          final model = await service.loadModel(modelFile.path, params);
          expect(
            await generate(
              service,
              client,
              service.createContext(model, params),
            ),
            custom,
          );
          expect(client.lastExtraContext?['enable_thinking'], isFalse);
        } finally {
          service.dispose();
        }
      });
    }

    for (final marker in [
      '<|im_start|>',
      '<|im_end|>',
      '<think>',
      '</think>',
      'enable_thinking',
    ]) {
      test('does not infer Qwen3 without $marker', () async {
        await modelFile.writeAsBytes(
          _thinkingBundle(
            modelType: 1,
            template: qwen3.template.replaceAll(marker, ''),
          ),
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        const params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        );
        try {
          final model = await service.loadModel(modelFile.path, params);
          expect(
            service.getMetadata(model),
            isNot(contains('tokenizer.chat_template')),
          );
          expect(
            await generate(
              service,
              client,
              service.createContext(model, params),
            ),
            isNull,
          );
        } finally {
          service.dispose();
        }
      });
    }

    for (final (name, modelType) in [('Qwen3.5-0.8B', 5), ('gemma-4-E2B', 8)]) {
      test('preserves the established $name native processor', () async {
        final file = File('${tempDir.path}/$name.litertlm');
        await file.writeAsBytes(
          _thinkingBundle(modelType: modelType, template: qwen3.template),
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        final params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          chatTemplate: qwen3.template,
        );
        try {
          final model = await service.loadModel(file.path, params);
          expect(
            await generate(
              service,
              client,
              service.createContext(model, params),
            ),
            isNull,
          );
        } finally {
          service.dispose();
        }
      });
    }

    for (final media in [
      LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
      LlamaAudioContent(bytes: Uint8List.fromList([1, 2, 3])),
    ]) {
      test('keeps the native ${media.runtimeType} processor', () async {
        await modelFile.writeAsBytes(_thinkingBundle(modelType: 5));
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        final params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          chatTemplate: qwen3.template,
        );
        try {
          final model = await service.loadModel(modelFile.path, params);
          expect(
            await generate(
              service,
              client,
              service.createContext(model, params),
              media: media,
            ),
            isNull,
          );
        } finally {
          service.dispose();
        }
      });
    }

    test('forgets bundle family on reload and free', () async {
      await modelFile.writeAsBytes(_thinkingBundle(modelType: 5));
      final service = LiteRtLmService();
      const params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
      );
      try {
        var model = await service.loadModel(modelFile.path, params);
        expect(
          service.getMetadata(model)['tokenizer.chat_template'],
          qwen3.template,
        );
        await modelFile.writeAsBytes(_thinkingBundle(modelType: 1));
        model = await service.loadModel(modelFile.path, params);
        expect(
          service.getMetadata(model),
          isNot(contains('tokenizer.chat_template')),
        );
        service.freeModel(model);
        model = await service.loadModel(modelFile.path, params);
        expect(
          service.getMetadata(model),
          isNot(contains('tokenizer.chat_template')),
        );
      } finally {
        service.dispose();
      }
    });

    for (final source in ['model type', 'bundle template', 'override']) {
      for (final basename in ['qwen.litertlm', 'download']) {
        for (final thinking in [false, true]) {
          test('$source $basename honours enableThinking=$thinking', () async {
            final file = File('${tempDir.path}/$basename');
            // LlmMetadata.llm_model_type.qwen3 (6 -> 5), no model weights.
            await file.writeAsBytes(
              _thinkingBundle(
                modelType: source == 'model type' ? 5 : 1,
                template: source == 'bundle template' ? qwen3.template : null,
              ),
            );
            final client = _FakeLiteRtLmRuntimeClient();
            final service = LiteRtLmService(clientFactory: () => client);
            final custom = '${qwen3.template}\ncustom';
            final params = ModelParams(
              liteRtLmBackend: LiteRtLmBackendPreference.cpu,
              chatTemplate: source == 'override' ? custom : null,
            );
            try {
              final model = await service.loadModel(file.path, params);
              final context = service.createContext(model, params);
              final pending = service
                  .generateChat(
                    context,
                    const [
                      LlamaChatMessage.fromText(
                        role: LlamaChatRole.user,
                        text: 'Hello',
                      ),
                    ],
                    const GenerationParams(maxTokens: 64),
                    enableThinking: thinking,
                  )
                  .toList();
              await client.generateStarted.future;
              client.generated.add('Hello');
              await client.generated.close();
              expect(await pending, [utf8.encode('Hello')]);
              expect(
                client.lastPromptTemplate,
                source == 'override' ? custom : qwen3.template,
              );
              expect(
                service.getMetadata(model)['tokenizer.chat_template'],
                client.lastPromptTemplate,
              );
              expect(
                service.getMetadata(model)['tokenizer.ggml.eos_token'],
                '<|im_end|>',
              );
              final rendered = Template(client.lastPromptTemplate!).render({
                'messages': [
                  {
                    'role': 'user',
                    'content': [
                      {'type': 'text', 'text': 'Hello'},
                    ],
                  },
                ],
                'add_generation_prompt': true,
                ...client.lastExtraContext!,
              });
              expect(rendered, contains('<|im_start|>user\nHello<|im_end|>'));
              expect(rendered.contains('<think>\n\n</think>'), !thinking);
            } finally {
              service.dispose();
            }
          });
        }
      }
    }
  });

  for (final name in ['Qwen3-0.6B', 'Qwen3.5-0.8B', 'gemma-4-E2B', 'unknown']) {
    for (final thinking in [false, true]) {
      test('$name native text template preserves thinking=$thinking', () async {
        final file = File('${tempDir.path}/$name.litertlm');
        await file.writeAsString('fake model');
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        const params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        );
        try {
          final model = await service.loadModel(file.path, params);
          final context = service.createContext(model, params);
          final pending = service
              .generateChat(
                context,
                const [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: 'Hello',
                  ),
                ],
                const GenerationParams(maxTokens: 64),
                enableThinking: thinking,
              )
              .toList();
          await client.generateStarted.future;
          client.generated.add('Hello');
          await client.generated.close();
          expect(await pending, [utf8.encode('Hello')]);
          expect(client.lastExtraContext?['enable_thinking'], thinking);
          if (name == 'Qwen3-0.6B') {
            expect(client.lastPromptTemplate, contains('enable_thinking'));
            expect(
              client.lastPromptTemplate,
              service.getMetadata(model)['tokenizer.chat_template'],
            );
          } else {
            expect(client.lastPromptTemplate, isNull);
          }
        } finally {
          service.dispose();
        }
      });
    }
  }

  for (final (clientName, nativeError, typeMatcher)
      in <(String, Object Function(String), Matcher)>[
        ('legacy', StateError.new, isA<StateError>()),
        (
          'v1',
          LiteRtLmSendFailureException.new,
          isA<LiteRtLmSendFailureException>(),
        ),
      ]) {
    for (final custom in [true, false]) {
      test('a failed $clientName native send '
          '${custom ? 'names' : 'does not name'} the '
          'content-parts change ${custom ? 'with' : 'without'} a custom '
          'template', () async {
        final file = File('${tempDir.path}/Qwen3-0.6B.litertlm');
        await file.writeAsString('fake model');
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        final params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          chatTemplate: custom ? "{{ 'x' + messages[0]['content'] }}" : null,
        );
        try {
          final model = await service.loadModel(file.path, params);
          final context = service.createContext(model, params);
          final pending = service.generateChat(context, const [
            LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
          ], const GenerationParams(maxTokens: 8)).toList();
          const nativeFailure =
              'litert_lm_conversation_send_message_stream rc=13';
          final failure = expectLater(
            pending,
            throwsA(
              allOf(
                typeMatcher,
                isA<Object>().having(
                  _nativeMessage,
                  'message',
                  custom
                      ? allOf(
                          startsWith('$nativeFailure ModelParams.chatTemplate'),
                          contains(
                            'list of {"type": "text", "text": ...} parts',
                          ),
                        )
                      : nativeFailure,
                ),
              ),
            ),
          );
          await client.generateStarted.future;
          client.generated.addError(nativeError(nativeFailure));
          await client.generated.close();
          await failure;
        } finally {
          service.dispose();
        }
      });
    }
  }

  test(
    'a v1 stream failure before output gets no custom-template note',
    () async {
      final file = File('${tempDir.path}/Qwen3-0.6B.litertlm');
      await file.writeAsString('fake model');
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      const params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        chatTemplate: '{{ messages[0].content }}',
      );
      final failure = LlamaModelException(
        'C API 1.0 stream failed: INVALID_ARGUMENT: Input token ids are too long',
      );
      try {
        final model = await service.loadModel(file.path, params);
        final context = service.createContext(model, params);
        final pending = service.generateChat(context, const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
        ], const GenerationParams(maxTokens: 8)).toList();
        final result = expectLater(pending, throwsA(same(failure)));
        await client.generateStarted.future;
        client.generated.addError(failure);
        await client.generated.close();
        await result;
      } finally {
        service.dispose();
      }
    },
  );

  test('a native failure after output started does not name the '
      'content-parts change', () async {
    final file = File('${tempDir.path}/Qwen3-0.6B.litertlm');
    await file.writeAsString('fake model');
    final client = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => client);
    const params = ModelParams(
      liteRtLmBackend: LiteRtLmBackendPreference.cpu,
      chatTemplate: '{{ messages[0].content }}',
    );
    try {
      final model = await service.loadModel(file.path, params);
      final context = service.createContext(model, params);
      final chunks = <List<int>>[];
      const nativeFailure = 'litert_lm_conversation_send_message_stream rc=13';
      final failure = expectLater(
        service
            .generateChat(
              context,
              const [
                LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
              ],
              // The stop sequence holds the chunk back from the caller.
              const GenerationParams(maxTokens: 8, stopSequences: ['<stop>']),
            )
            .forEach(chunks.add),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            nativeFailure,
          ),
        ),
      );
      await client.generateStarted.future;
      client.generated
        ..add('Hel')
        ..addError(StateError(nativeFailure));
      await client.generated.close();
      await failure;
      expect(chunks, isEmpty);
    } finally {
      service.dispose();
    }
  });

  for (final withMedia in [false, true]) {
    test(
      'Qwen3 custom text override and native media boundary: $withMedia',
      () async {
        final file = File('${tempDir.path}/Qwen3-0.6B.litertlm');
        await file.writeAsString('fake model');
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        const custom = '{{ messages[0].content }}';
        const params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          chatTemplate: custom,
        );
        try {
          final model = await service.loadModel(file.path, params);
          final context = service.createContext(model, params);
          final pending = service
              .generateChat(
                context,
                [
                  LlamaChatMessage.withContent(
                    role: LlamaChatRole.user,
                    content: [
                      const LlamaTextContent('Hello'),
                      if (withMedia)
                        LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
                    ],
                  ),
                ],
                const GenerationParams(maxTokens: 64),
                enableThinking: false,
              )
              .toList();
          await client.generateStarted.future;
          client.generated.add('Hello');
          await client.generated.close();
          expect(await pending, [utf8.encode('Hello')]);
          expect(client.lastPromptTemplate, withMedia ? isNull : custom);
        } finally {
          service.dispose();
        }
      },
    );
  }

  test(
    'loads local litertlm bundles without initializing native runtime',
    () async {
      final service = LiteRtLmService();

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(
            contextSize: 2048,
            preferredBackend: GpuBackend.cpu,
          ),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(contextSize: 1024),
        );

        expect(modelHandle, 1);
        expect(contextHandle, 1);
        expect(service.getContextSize(contextHandle), 1024);
        expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
        expect(service.getResolvedGpuLayers(), 0);
        expect(
          service.getMetadata(modelHandle),
          containsPair('general.file_type', 'litertlm'),
        );
        expect(service.getAvailableBackendInfo(), contains('cpu'));

        service.freeContext(contextHandle);
        service.freeModel(modelHandle);

        final uppercaseModelFile = File('${tempDir.path}/MODEL.LITERTLM');
        await uppercaseModelFile.writeAsString('fake model');
        final uppercaseModelHandle = await service.loadModel(
          uppercaseModelFile.path,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );
        expect(uppercaseModelHandle, isNot(modelHandle));
        expect(
          service.getMetadata(uppercaseModelHandle),
          containsPair('general.name', 'MODEL.LITERTLM'),
        );
        service.freeModel(uppercaseModelHandle);
      } finally {
        service.dispose();
      }
    },
  );

  test('invalidates stale model and context handles after reload', () async {
    final service = LiteRtLmService();
    final secondModelFile = File('${tempDir.path}/second.litertlm');
    await secondModelFile.writeAsString('fake model');

    try {
      final firstModelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );
      final firstContextHandle = service.createContext(
        firstModelHandle,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );

      final secondModelHandle = await service.loadModel(
        secondModelFile.path,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );
      final secondContextHandle = service.createContext(
        secondModelHandle,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );

      expect(secondModelHandle, isNot(firstModelHandle));
      expect(secondContextHandle, isNot(firstContextHandle));
      expect(() => service.getMetadata(firstModelHandle), throwsStateError);
      expect(
        () => service.getContextSize(firstContextHandle),
        throwsStateError,
      );
      expect(() => service.freeContext(firstContextHandle), throwsStateError);
      expect(() => service.freeModel(firstModelHandle), throwsStateError);
      expect(
        service.getMetadata(secondModelHandle),
        containsPair('general.name', 'second.litertlm'),
      );
      expect(service.getContextSize(secondContextHandle), 4096);
    } finally {
      service.dispose();
    }
  });

  test('names a bundle whose path holds %, # and ? literally', () async {
    final service = LiteRtLmService();
    final name = Platform.isWindows
        ? 'gemma-4 100%#1.litertlm'
        : 'gemma-4 100%#?.litertlm';
    final bundle = File('${tempDir.path}/100% a#b%zz%25/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync('fake model');

    try {
      final modelHandle = await service.loadModel(
        bundle.path,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );

      expect(
        service.getMetadata(modelHandle),
        containsPair('general.name', name),
      );
    } finally {
      service.dispose();
    }
  });

  test('exposes Gemma 4 chat template metadata for Gemma 4 bundles', () async {
    final service = LiteRtLmService();
    final gemmaModelFile = File('${tempDir.path}/gemma-4-E2B-it.litertlm');
    await gemmaModelFile.writeAsString('fake model');

    try {
      final modelHandle = await service.loadModel(
        gemmaModelFile.path,
        const ModelParams(
          contextSize: 2048,
          chatTemplate: 'custom {{ message }}',
        ),
      );
      final metadata = service.getMetadata(modelHandle);

      expect(metadata, containsPair('general.name', 'gemma-4-E2B-it.litertlm'));
      expect(metadata, containsPair('llm.context_length', '2048'));
      expect(
        metadata,
        containsPair('tokenizer.chat_template', 'custom {{ message }}'),
      );
      expect(metadata, containsPair('tokenizer.ggml.bos_token', '<bos>'));
      expect(metadata, containsPair('tokenizer.ggml.eos_token', '<turn|>'));
    } finally {
      service.dispose();
    }
  });

  test('exposes the built-in Gemma 4 template when no override is set', () async {
    final service = LiteRtLmService();
    final gemmaModelFile = File('${tempDir.path}/gemma-4-E2B-it.litertlm');
    await gemmaModelFile.writeAsString('fake model');

    try {
      final modelHandle = await service.loadModel(
        gemmaModelFile.path,
        const ModelParams(contextSize: 2048),
      );
      final template = service.getMetadata(
        modelHandle,
      )['tokenizer.chat_template'];

      // The full canonical template renders tool declarations and the thinking
      // channel — unlike the previous stub, which omitted both.
      expect(template, isNotNull);
      expect(template, contains('format_function_declaration'));
      expect(template, contains('<|tool>'));
      expect(template, contains('<|think|>'));
      // The native runtime adds the start token, so the template must not emit
      // its own BOS (which would double it).
      expect(template, isNot(contains('bos_token')));
    } finally {
      service.dispose();
    }
  });

  test('renders with an empty load template instead of the built-in '
      'one', () async {
    final service = LiteRtLmService();
    final gemmaModelFile = File('${tempDir.path}/gemma-4-E2B-it.litertlm');
    await gemmaModelFile.writeAsString('fake model');

    try {
      final modelHandle = await service.loadModel(
        gemmaModelFile.path,
        const ModelParams(chatTemplate: ''),
      );

      expect(
        service.getMetadata(modelHandle),
        containsPair('tokenizer.chat_template', ''),
      );
      const messages = [
        {'role': 'user', 'content': 'hello'},
      ];
      final rendered = service.applyChatTemplate(modelHandle, messages);
      expect(rendered, isNot(contains('<|turn>')));
      expect(
        rendered,
        service.applyChatTemplate(modelHandle, messages, customTemplate: ''),
      );
    } finally {
      service.dispose();
    }
  });

  test('applies the parsing template in Dart', () async {
    const embedded = 'EMBEDDED {{ messages[0].content }}';
    final service = LiteRtLmService(readBundleChatTemplate: (_) => embedded);
    final gemmaModelFile = File('${tempDir.path}/gemma-4-E2B-it.litertlm');
    await gemmaModelFile.writeAsString('fake model');

    try {
      final modelHandle = await service.loadModel(
        gemmaModelFile.path,
        const ModelParams(contextSize: 2048),
      );
      expect(
        service.getMetadata(modelHandle),
        containsPair('tokenizer.chat_template', embedded),
      );

      final rendered = service.applyChatTemplate(modelHandle, const [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'hello'},
          ],
        },
      ]);

      expect(rendered, contains('<|turn>user\nhello<turn|>'));
      // Thinking is enabled by default: the canonical template emits a
      // `<|think|>` system block and leaves the model turn open.
      expect(rendered, contains('<|turn>system\n<|think|>\n<turn|>'));
      expect(rendered, endsWith('<|turn>model\n'));

      final custom = service.applyChatTemplate(
        modelHandle,
        const [
          {'role': 'user', 'content': 'hello'},
        ],
        customTemplate:
            '{{ messages[0]["role"] }}:{{ messages[0]["content"] }}'
            '{% if add_generation_prompt %}:assistant{% endif %}',
      );
      expect(custom, 'user:hello:assistant');

      expect(
        () => service.applyChatTemplate(modelHandle, const [
          {
            'role': 'user',
            'content': [
              {'type': 'text', 'text': 'describe this'},
              {
                'type': 'image_url',
                'image_url': {'url': 'file:///tmp/image.png'},
              },
            ],
          },
        ]),
        throwsUnsupportedError,
      );

      final mappedContent = service.applyChatTemplate(modelHandle, const [
        {
          'role': 'user',
          'content': {'type': 'text', 'text': 'mapped'},
        },
        {
          'role': 'user',
          'content': {'type': 'custom', 'value': 7},
        },
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'part'},
            ' tail',
            {'type': 'custom', 'value': 1},
          ],
        },
        {'role': 'user', 'content': 42},
      ]);

      expect(mappedContent, contains('<|turn>user\nmapped<turn|>'));
      expect(
        mappedContent,
        contains('<|turn>user\n{type: custom, value: 7}<turn|>'),
      );
      expect(
        mappedContent,
        contains('<|turn>user\npart tail{type: custom, value: 1}<turn|>'),
      );
      expect(mappedContent, contains('<|turn>user\n42<turn|>'));

      expect(
        () => service.applyChatTemplate(modelHandle, const [
          {
            'role': 'user',
            'content': {'type': 'input_audio', 'data': '...'},
          },
        ]),
        throwsUnsupportedError,
      );
    } finally {
      service.dispose();
    }
  });

  for (final device in [ComputeDevice.auto, ComputeDevice.gpu]) {
    test('native LiteRT-LM rejects RPC with device ${device.name}', () async {
      final service = LiteRtLmService();
      addTearDown(service.dispose);
      final params = ModelParams(
        device: device,
        preferredBackend: GpuBackend.rpc,
      );
      final unsupported = isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        contains('GpuBackend.rpc'),
      );
      await expectLater(
        service.loadModel('unused.litertlm', params),
        throwsA(unsupported),
      );
    });
  }

  test('resolves LiteRT-LM backend preference from model params', () async {
    final service = LiteRtLmService();
    final throwsUnavailableGpu = liteRtLmGateAbi() == Abi.macosX64
        ? throwsA(isA<LlamaUnsupportedException>())
        : throwsArgumentError;

    try {
      var modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(),
      );
      expect(
        service.getActiveBackendName(),
        'LiteRT-LM ${_expectedAutoLiteRtLmBackend()}',
      );
      service.freeModel(modelHandle);

      modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(preferredBackend: GpuBackend.blas),
      );
      expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
      service.freeModel(modelHandle);

      final gpuLikeBackends = <GpuBackend>[
        GpuBackend.vulkan,
        GpuBackend.metal,
        GpuBackend.cuda,
        GpuBackend.opencl,
        GpuBackend.hip,
      ];
      for (final preferredBackend in gpuLikeBackends) {
        if (service.getAvailableBackendInfo().contains('gpu')) {
          modelHandle = await service.loadModel(
            modelFile.path,
            ModelParams(preferredBackend: preferredBackend),
          );
          expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
          service.freeModel(modelHandle);
        } else {
          expect(
            () => service.loadModel(
              modelFile.path,
              ModelParams(preferredBackend: preferredBackend),
            ),
            throwsUnavailableGpu,
          );
        }
      }

      modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(gpuLayers: 0),
      );
      expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
      expect(service.getResolvedGpuLayers(), 0);
      service.freeModel(modelHandle);

      modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(),
        backendOverride: ' CPU ',
      );
      expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
      expect(service.getResolvedGpuLayers(), 0);
      service.freeModel(modelHandle);

      modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(
          preferredBackend: GpuBackend.metal,
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        ),
      );
      expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
      service.freeModel(modelHandle);

      if (service.getAvailableBackendInfo().contains('gpu')) {
        modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
        );
        expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
        service.freeModel(modelHandle);
      } else {
        expect(
          () => service.loadModel(
            modelFile.path,
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
          ),
          throwsUnavailableGpu,
        );
      }

      if (liteRtLmGateAbi() == Abi.androidArm64) {
        modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.npu),
        );
        expect(service.getActiveBackendName(), 'LiteRT-LM npu');
      } else {
        expect(
          () => service.loadModel(
            modelFile.path,
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.npu),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      }
    } finally {
      service.dispose();
    }
  });

  group('macOS ABI GPU selection', () {
    void runOn(Abi abi) {
      debugLiteRtLmAbiOverride = abi;
      addTearDown(() => debugLiteRtLmAbiOverride = null);
    }

    final macOsX64Gpu = throwsA(
      isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        contains('LiteRT-LM GPU is not available on macOS x86_64'),
      ),
    );

    test('macOS arm64 auto selection loads GPU', () async {
      runOn(Abi.macosArm64);
      final service = LiteRtLmService(
        clientFactory: () => _FakeLiteRtLmRuntimeClient(),
      );
      try {
        expect(service.getGpuSupport(), isTrue);
        final model = await service.loadModel(
          modelFile.path,
          const ModelParams(),
        );
        expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
        expect(service.getResolvedGpuLayers(), ModelParams.maxGpuLayers);
        service.freeModel(model);

        await service.loadModel(
          modelFile.path,
          const ModelParams(device: ComputeDevice.gpu),
        );
        expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
      } finally {
        service.dispose();
      }
    });

    test('macOS x86_64 auto selection loads CPU', () async {
      runOn(Abi.macosX64);
      final service = LiteRtLmService(
        clientFactory: () => _FakeLiteRtLmRuntimeClient(),
      );
      try {
        expect(service.getGpuSupport(), isFalse);
        expect(service.getAvailableBackendInfo(), const ['cpu']);
        expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
        final model = await service.loadModel(
          modelFile.path,
          const ModelParams(),
        );
        expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
        expect(service.getResolvedGpuLayers(), 0);
        service.freeModel(model);
      } finally {
        service.dispose();
      }
    });

    test('macOS x86_64 GPU requests throw LlamaUnsupportedException', () async {
      runOn(Abi.macosX64);
      final service = LiteRtLmService(
        clientFactory: () => _FakeLiteRtLmRuntimeClient(),
      );
      try {
        for (final params in const [
          ModelParams(device: ComputeDevice.gpu),
          ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
          ModelParams(preferredBackend: GpuBackend.metal),
        ]) {
          await expectLater(
            service.loadModel(modelFile.path, params),
            macOsX64Gpu,
            reason: '$params',
          );
        }
        await expectLater(
          service.loadModel(
            modelFile.path,
            const ModelParams(),
            backendOverride: 'gpu',
          ),
          macOsX64Gpu,
        );

        final model = await service.loadModel(
          modelFile.path,
          const ModelParams(device: ComputeDevice.cpu),
        );
        expect(
          () => service.createContext(
            model,
            const ModelParams(device: ComputeDevice.gpu),
          ),
          macOsX64Gpu,
        );
      } finally {
        service.dispose();
      }
    });
  });

  group('ModelParams.device', () {
    Matcher unsupported(List<String> parts) => throwsA(
      isA<LlamaUnsupportedException>().having(
        (e) => e.message,
        'message',
        allOf([for (final part in parts) contains(part)]),
      ),
    );

    test('selects the LiteRT-LM backend it names', () async {
      late _FakeLiteRtLmRuntimeClient client;
      final service = LiteRtLmService(
        clientFactory: () => client = _FakeLiteRtLmRuntimeClient(),
      );
      try {
        for (final (device, backend) in [
          (ComputeDevice.cpu, 'cpu'),
          if (service.getAvailableBackendInfo().contains('gpu'))
            (ComputeDevice.gpu, 'gpu'),
        ]) {
          final params = ModelParams(device: device);
          final model = await service.loadModel(modelFile.path, params);
          service.createContext(model, params);
          await service.tokenize(model, 'hi', true);

          expect(service.getActiveBackendName(), 'LiteRT-LM $backend');
          expect(client.lastBackend, backend);
          service.freeModel(model);
        }
      } finally {
        service.dispose();
      }
    });

    test('an unavailable device throws LlamaUnsupportedException', () async {
      final service = LiteRtLmService();
      try {
        for (final device in [
          if (!Platform.isAndroid) ComputeDevice.npu,
          if (!service.getAvailableBackendInfo().contains('gpu'))
            ComputeDevice.gpu,
        ]) {
          await expectLater(
            service.loadModel(modelFile.path, ModelParams(device: device)),
            unsupported(
              device == ComputeDevice.gpu && liteRtLmGateAbi() == Abi.macosX64
                  ? ['LiteRT-LM GPU is not available on macOS x86_64']
                  : ['ComputeDevice.${device.name}', Platform.operatingSystem],
            ),
          );
        }
      } finally {
        service.dispose();
      }
    });

    test('an explicit device rejects the deprecated constructor '
        'preferredBackend', () async {
      final service = LiteRtLmService();
      try {
        await expectLater(
          service.loadModel(
            modelFile.path,
            const ModelParams(device: ComputeDevice.cpu),
            backendOverride: 'cpu',
          ),
          unsupported(['Set only ModelParams.device']),
        );
      } finally {
        service.dispose();
      }
    });

    test('a GPU engine that fails to start throws '
        'LlamaUnsupportedException, and LlamaModelException under auto when '
        'the CPU fails too', () async {
      if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
        markTestSkipped('No LiteRT-LM GPU backend on this platform.');
        return;
      }
      for (final device in [ComputeDevice.gpu, ComputeDevice.auto]) {
        final service = LiteRtLmService(
          clientFactory: () => _FakeLiteRtLmRuntimeClient(
            initializeError: LiteRtLmEngineCreateError('delegate init failed.'),
          ),
          // No cache directory is passed, so the message names none.
          useTempCacheDir: false,
        );
        try {
          final params = ModelParams(
            device: device,
            preferredBackend: GpuBackend.metal,
          );
          final model = await service.loadModel(modelFile.path, params);
          service.createContext(model, params);

          await expectLater(
            service.tokenize(model, 'hi', true),
            device == ComputeDevice.gpu
                ? unsupported([
                    'ComputeDevice.gpu',
                    'gpu engine',
                    Platform.operatingSystem,
                    'model file',
                    'delegate init failed. Load with ComputeDevice.cpu',
                  ])
                : throwsA(
                    isA<LlamaModelException>().having(
                      (error) => error.message,
                      'message',
                      'delegate init failed.',
                    ),
                  ),
          );
        } finally {
          service.dispose();
        }
      }
    });

    const gpuBufferLimitDetail =
        'Buffer with size - 155582464 bytes can not be '
        'created. Max buffer size for this GPU - 134217728 bytes. Shape - '
        '{bhwdc, {1, 1, 1, 1, 155582464}}, data type - uint8.; INT8 weights '
        'tensor 2101 with shape [151936, 1, 1, 1024] is not supported '
        'on this WebGPU device.';
    for (final (name, code, detail, cacheDirIsExplicit, hasCacheHint) in [
      (
        'GPU buffer limit with a configured cache',
        8,
        'RESOURCE_EXHAUSTED: $gpuBufferLimitDetail',
        true,
        false,
      ),
      (
        'GPU buffer limit with the temp cache',
        8,
        'RESOURCE_EXHAUSTED: $gpuBufferLimitDetail',
        false,
        false,
      ),
      (
        'GPU allocation limit',
        8,
        'Requested allocation size - 155582464 bytes. '
            'Max allocation size for this GPU - 134217728 bytes. '
            'Shape - {bhwdc, {1, 1, 1, 1, 155582464}}, data type - uint8.',
        true,
        false,
      ),
      (
        'WebGPU intermediate tensor limit',
        8,
        "Intermediate tensor 2101 requires 155582464 bytes, which exceeds "
            "the device's max buffer size of 134217728 bytes.",
        true,
        false,
      ),
      for (final (kind, dimension) in const [
        ('Image buffer', 'width'),
        ('Image3D', 'width'),
        ('Image3D', 'height'),
        ('Image3D', 'depth'),
        ('Image2DArray', 'width'),
        ('Image2DArray', 'height'),
        ('Image2DArray', 'layers'),
        ('Image2D', 'width'),
        ('Image2D', 'height'),
      ])
        (
          'GPU $kind $dimension limit',
          8,
          '$kind with $dimension - 512 can not be created. Max '
              '${kind == 'Image buffer' ? 'image buffer' : kind} '
              '$dimension for this GPU - 128. Shape - {bhwdc, {1, 1, 1, 1, 512}}, '
              'data type - uint8.',
          true,
          false,
        ),
      (
        'GPU texture channel limit',
        8,
        'Image2D with channels - 8 can not be created.',
        true,
        false,
      ),
      (
        'GPU texture layout refusal',
        8,
        "Image2D doesn't support this pixel layout.",
        true,
        false,
      ),
      ('unrelated resource exhaustion', 8, 'Allocation failed.', true, true),
      (
        'platform address-space limit',
        8,
        'Intermediate tensor 2101 requires 155582464 bytes, which exceeds '
            'the platform address space.',
        true,
        true,
      ),
      (
        'image dimensions that do not describe the same limit',
        8,
        'Image2D with width - 512 can not be created. '
            'Max Image2D height for this GPU - 128.',
        true,
        true,
      ),
      (
        'allocation limit without the allowed size',
        8,
        'Requested allocation size - 155582464 bytes.',
        true,
        true,
      ),
      (
        'WebGPU limit without the allowed size',
        8,
        "Intermediate tensor 2101 requires 155582464 bytes, which exceeds "
            "the device's max buffer size of unknown bytes.",
        true,
        true,
      ),
      (
        'resource exhaustion without the allowed size',
        8,
        'Buffer with size - 155582464 bytes can not be created.',
        true,
        true,
      ),
      ('different status', 9, gpuBufferLimitDetail, true, true),
      ('older runtime', null, null, true, true),
    ]) {
      test('GPU engine load error for $name', () async {
        if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
          markTestSkipped('No LiteRT-LM GPU backend on this platform.');
          return;
        }
        final nativeError = code == null
            ? null
            : liteRtLmNativeErrorDetail(code: code, message: detail!);
        LiteRtLmEngineCreateError? initializeError;
        try {
          liteRtLmCheckEngineCreated(
            0,
            backend: 'gpu',
            modelPath: modelFile.path,
            nativeError: nativeError,
          );
        } on LiteRtLmEngineCreateError catch (error) {
          initializeError = error;
        }
        final service = LiteRtLmService(
          clientFactory: () =>
              _FakeLiteRtLmRuntimeClient(initializeError: initializeError!),
        );
        addTearDown(service.dispose);
        final params = ModelParams(
          device: ComputeDevice.gpu,
          liteRtLmCacheDir: cacheDirIsExplicit ? '${tempDir.path}/cache' : null,
        );
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);
        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('Load with ComputeDevice.cpu'),
                contains(nativeError ?? 'try backend "cpu".'),
                hasCacheHint
                    ? contains('Engine creation also fails when')
                    : isNot(contains('Engine creation also fails when')),
              ),
            ),
          ),
        );
      });
    }

    test('GPU limit followed by CPU failure keeps the cache hint', () async {
      if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
        markTestSkipped('No LiteRT-LM GPU backend on this platform.');
        return;
      }
      final nativeError = liteRtLmNativeErrorDetail(
        code: 8,
        message: gpuBufferLimitDetail,
      );
      late final LiteRtLmEngineCreateError gpuError;
      try {
        liteRtLmCheckEngineCreated(
          0,
          backend: 'gpu',
          modelPath: modelFile.path,
          nativeError: nativeError,
        );
      } on LiteRtLmEngineCreateError catch (error) {
        gpuError = error;
      }
      final clients = [
        _FakeLiteRtLmRuntimeClient(initializeError: gpuError),
        _FakeLiteRtLmRuntimeClient(
          initializeError: LiteRtLmEngineCreateError(
            'CPU initialization failed.',
          ),
        ),
      ];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
      );
      addTearDown(service.dispose);
      final params = ModelParams(
        preferredBackend: GpuBackend.metal,
        liteRtLmCacheDir: '${tempDir.path}/cache',
      );
      final model = await service.loadModel(modelFile.path, params);
      service.createContext(model, params);

      await expectLater(
        service.tokenize(model, 'hi', true),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains(nativeError),
              contains('CPU initialization failed.'),
              contains('runtime cannot write ModelParams.liteRtLmCacheDir'),
              isNot(contains('try backend "cpu"')),
              isNot(contains('Load with ComputeDevice.cpu')),
            ),
          ),
        ),
      );
      expect(clients.map((client) => client.lastBackend), ['gpu', 'cpu']);
    });

    test('an engine that fails to start with a caller-supplied cache '
        'directory names it as a possible cause', () async {
      for (final device in [
        ComputeDevice.cpu,
        if (liteRtLmNativeGpuSupportedOnCurrentPlatform()) ComputeDevice.gpu,
      ]) {
        final service = LiteRtLmService(
          clientFactory: () => _FakeLiteRtLmRuntimeClient(
            initializeError: LiteRtLmEngineCreateError('no engine.'),
          ),
        );
        try {
          final params = ModelParams(
            device: device,
            liteRtLmCacheDir: '${tempDir.path}/cache',
          );
          final model = await service.loadModel(modelFile.path, params);
          service.createContext(model, params);

          await expectLater(
            service.tokenize(model, 'hi', true),
            throwsA(
              isA<LlamaException>()
                  .having(
                    (error) => error,
                    'type',
                    device == ComputeDevice.gpu
                        ? isA<LlamaUnsupportedException>()
                        : isA<LlamaModelException>(),
                  )
                  .having(
                    (error) => error.message,
                    'message',
                    contains(
                      'no engine. Engine creation also fails when the '
                      'runtime cannot write ModelParams.liteRtLmCacheDir.',
                    ),
                  ),
            ),
          );
        } finally {
          service.dispose();
        }
      }
    });

    test('the cache-directory hint names the option as '
        'LiteRtLmModelParams spells it', () async {
      final service = LiteRtLmService(
        clientFactory: () => _FakeLiteRtLmRuntimeClient(
          initializeError: LiteRtLmEngineCreateError('no engine.'),
        ),
      );
      try {
        final params = LiteRtLmModelParams(
          device: ComputeDevice.cpu,
          cacheDir: '${tempDir.path}/cache',
        );
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);

        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              contains('write LiteRtLmModelParams.cacheDir.'),
            ),
          ),
        );
      } finally {
        service.dispose();
      }
    });

    for (final linked in [false, true]) {
      test('an engine that fails to start with '
          '${linked ? "a linked bundle's directory" : 'the default temp '
                    'directory'} as its cache directory names a cache '
          'directory as a possible cause', () async {
        final service = LiteRtLmService(
          clientFactory: () => _FakeLiteRtLmRuntimeClient(
            initializeError: LiteRtLmEngineCreateError('no engine.'),
          ),
          linkParentDirectory: await Directory(
            '${tempDir.path}/links',
          ).create(),
          useTempCacheDir: !linked,
        );
        final extensionless = File('${tempDir.path}/download');
        await extensionless.writeAsString('LITERTLM fake model');
        try {
          const params = ModelParams(device: ComputeDevice.cpu);
          final model = await service.loadModel(
            linked ? extensionless.path : modelFile.path,
            params,
          );
          service.createContext(model, params);

          await expectLater(
            service.tokenize(model, 'hi', true),
            throwsA(
              isA<LlamaModelException>().having(
                (error) => error.message,
                'message',
                'no engine. Engine creation also fails when the runtime '
                    'cannot write its cache directory; set '
                    'LiteRtLmModelParams.cacheDir '
                    '(ModelParams.liteRtLmCacheDir) to one it can write.',
              ),
            ),
          );
        } finally {
          service.dispose();
        }
      }, testOn: '!windows');
    }

    for (final fails in [false, true]) {
      test('a linked bundle in a directory the process cannot write runs '
          'on the temp cache directory${fails ? ', and its failed engine '
                    'names a cache directory' : ''}', () async {
        final client = _FakeLiteRtLmRuntimeClient(
          initializeError: fails
              ? LiteRtLmEngineCreateError('no engine.')
              : null,
        );
        final service = LiteRtLmService(
          clientFactory: () => client,
          linkParentDirectory: await Directory(
            '${tempDir.path}/links',
          ).create(),
          useTempCacheDir: false,
        );
        final models = await Directory('${tempDir.path}/models').create();
        final extensionless = File('${models.path}/download');
        await extensionless.writeAsString('LITERTLM fake model');
        if (!makeReadOnly(models)) {
          markTestSkipped(
            'This user writes a directory without write permission.',
          );
          service.dispose();
          return;
        }
        try {
          const params = ModelParams(device: ComputeDevice.cpu);
          final model = await service.loadModel(extensionless.path, params);
          service.createContext(model, params);

          final tokenized = service.tokenize(model, 'hi', true);
          if (fails) {
            await expectLater(
              tokenized,
              throwsA(
                isA<LlamaModelException>().having(
                  (error) => error.message,
                  'message',
                  allOf(startsWith('no engine.'), contains('cache directory')),
                ),
              ),
            );
          } else {
            await tokenized;
          }
          expect(
            await Link(client.lastModelPath!).target(),
            extensionless.absolute.path,
          );
          expect(
            client.lastCacheDir,
            '${suiteTemp().path}/${liteRtLmFallbackCacheDirectoryName()}',
          );
        } finally {
          service.dispose();
        }
      }, testOn: '!windows');
    }

    test('a caller-supplied cache directory the process cannot write is '
        'still passed to the runtime and named when the engine '
        'fails', () async {
      final client = _FakeLiteRtLmRuntimeClient(
        initializeError: LiteRtLmEngineCreateError('no engine.'),
      );
      final service = LiteRtLmService(
        clientFactory: () => client,
        linkParentDirectory: await Directory('${tempDir.path}/links').create(),
        useTempCacheDir: false,
      );
      final models = await Directory('${tempDir.path}/models').create();
      final extensionless = File('${models.path}/download');
      await extensionless.writeAsString('LITERTLM fake model');
      final cacheDir = await Directory('${tempDir.path}/cache').create();
      makeReadOnly(models);
      makeReadOnly(cacheDir);
      try {
        final params = ModelParams(
          device: ComputeDevice.cpu,
          liteRtLmCacheDir: cacheDir.path,
        );
        final model = await service.loadModel(extensionless.path, params);
        service.createContext(model, params);

        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              'no engine. Engine creation also fails when the runtime '
                  'cannot write ModelParams.liteRtLmCacheDir.',
            ),
          ),
        );
        expect(client.lastCacheDir, cacheDir.path);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('a GPU load whose runtime library cannot open keeps the runtime '
        'error', () async {
      if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
        markTestSkipped('No LiteRT-LM GPU backend on this platform.');
        return;
      }
      final service = LiteRtLmService(
        clientFactory: () => _FakeLiteRtLmRuntimeClient(
          initializeError: ArgumentError('Failed to load dynamic library'),
        ),
      );
      try {
        const params = ModelParams(device: ComputeDevice.gpu);
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);

        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsArgumentError,
        );
      } finally {
        service.dispose();
      }
    });
  });

  test('treats negative gpuLayers as every layer, not the CPU', () async {
    final service = LiteRtLmService();
    final throwsUnavailableGpu = liteRtLmGateAbi() == Abi.macosX64
        ? throwsA(isA<LlamaUnsupportedException>())
        : throwsArgumentError;

    try {
      for (final gpuLayers in [-1, -2]) {
        var modelHandle = await service.loadModel(
          modelFile.path,
          ModelParams(gpuLayers: gpuLayers),
        );
        expect(
          service.getActiveBackendName(),
          'LiteRT-LM ${_expectedAutoLiteRtLmBackend()}',
        );
        service.freeModel(modelHandle);

        final metal = ModelParams(
          gpuLayers: gpuLayers,
          preferredBackend: GpuBackend.metal,
        );
        if (service.getAvailableBackendInfo().contains('gpu')) {
          modelHandle = await service.loadModel(modelFile.path, metal);
          expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
          expect(service.getResolvedGpuLayers(), ModelParams.maxGpuLayers);
          service.freeModel(modelHandle);
        } else {
          expect(
            () => service.loadModel(modelFile.path, metal),
            throwsUnavailableGpu,
          );
        }

        modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(gpuLayers: 0),
        );
        expect(
          () => service.createContext(modelHandle, metal),
          anyOf(throwsArgumentError, throwsUnavailableGpu),
        );
        service.freeModel(modelHandle);
      }
    } finally {
      service.dispose();
    }
  });

  test('rejects explicit backend changes during context creation', () async {
    final service = LiteRtLmService();

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(gpuLayers: 0),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(gpuLayers: 0),
      );

      expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
      expect(service.getContextSize(contextHandle), 4096);
      service.freeContext(contextHandle);

      if (service.getAvailableBackendInfo().contains('gpu')) {
        expect(
          () => service.createContext(
            modelHandle,
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
          ),
          throwsA(
            isA<ArgumentError>().having(
              (error) => error.message.toString(),
              'message',
              allOf(contains('cannot change'), contains('cpu to gpu')),
            ),
          ),
        );
      }

      expect(
        () => service.createContext(
          modelHandle,
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.npu),
        ),
        throwsA(
          liteRtLmGateAbi() == Abi.androidArm64
              ? isA<ArgumentError>().having(
                  (error) => error.message.toString(),
                  'message',
                  allOf(contains('cannot change'), contains('cpu to npu')),
                )
              : isA<LlamaUnsupportedException>().having(
                  (error) => error.message,
                  'message',
                  allOf(
                    contains(Platform.operatingSystem),
                    contains('android_arm64'),
                  ),
                ),
        ),
      );
    } finally {
      service.dispose();
    }
  });

  test(
    'createContext rejects NPU selectors with LlamaUnsupportedException outside android_arm64',
    () async {
      for (final abi in {Abi.current(), Abi.androidX64}) {
        if (abi == Abi.androidArm64) continue;
        debugLiteRtLmAbiOverride = abi;
        final service = LiteRtLmService();
        try {
          final modelHandle = await service.loadModel(
            modelFile.path,
            const ModelParams(device: ComputeDevice.cpu),
          );
          for (final params in const [
            ModelParams(device: ComputeDevice.npu),
            ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.npu),
          ]) {
            expect(
              () => service.createContext(modelHandle, params),
              throwsA(
                isA<LlamaUnsupportedException>().having(
                  (error) => error.message,
                  'message',
                  allOf(
                    contains(Platform.operatingSystem),
                    contains('android_arm64'),
                  ),
                ),
              ),
            );
          }
        } finally {
          service.dispose();
          debugLiteRtLmAbiOverride = null;
        }
      }
    },
  );

  test('rejects unsupported LiteRT-LM load-time model params', () async {
    final service = LiteRtLmService();

    try {
      await expectLater(
        () =>
            service.loadModel(modelFile.path, const ModelParams(gpuLayers: 12)),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('gpuLayers=12'),
          ),
        ),
      );

      await expectLater(
        () => service.loadModel(
          modelFile.path,
          const ModelParams(contextSize: 0),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('contextSize=0'),
          ),
        ),
      );

      await expectLater(
        () => service.loadModel(
          modelFile.path,
          const ModelParams(
            gpuLayers: 12,
            liteRtLmBackend: LiteRtLmBackendPreference.gpu,
          ),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('gpuLayers=12'),
          ),
        ),
      );

      await expectLater(
        () => service.loadModel(
          modelFile.path,
          const ModelParams(batchSize: 128, useMlock: true),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(contains('batchSize'), contains('useMlock')),
          ),
        ),
      );

      await expectLater(
        () => service.loadModel(
          modelFile.path,
          const ModelParams(
            splitMode: ModelSplitMode.none,
            mainGpu: 1,
            loras: [
              LoraAdapterConfig(path: 'adapter-a.bin'),
              LoraAdapterConfig(path: 'adapter-b.bin', scale: 0.5),
            ],
            numberOfThreadsBatch: 3,
            microBatchSize: 64,
            maxParallelSequences: 2,
            maxParallelGenerations: 2,
            useMmap: false,
            flashAttention: FlashAttention.enabled,
            cacheTypeK: KvCacheType.q8_0,
            cacheTypeV: KvCacheType.q4_0,
            kvUnified: true,
            ropeFrequencyBase: 10000,
            ropeFrequencyScale: 1.0,
            yarnExtFactor: 0,
          ),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            predicate<String>(
              (message) => const <String>[
                'splitMode',
                'mainGpu',
                'loras.length=2',
                'loras.scale',
                'numberOfThreadsBatch',
                'microBatchSize',
                'maxParallelSequences',
                'maxParallelGenerations',
                'useMmap=false',
                'flashAttention',
                'cacheTypeK',
                'cacheTypeV',
                'kvUnified',
                'ropeFrequencyBase',
                'ropeFrequencyScale',
                'yarnExtFactor',
              ].every(message.contains),
              'contains every unsupported ModelParams field',
            ),
          ),
        ),
      );

      expect(
        () => service.loadModel(
          modelFile.path,
          const ModelParams(),
          backendOverride: 'directml',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message.toString(),
            'message',
            allOf(contains('must be cpu, gpu, or npu'), contains('directml')),
          ),
        ),
      );

      expect(
        service.getActiveBackendName(),
        'LiteRT-LM ${_expectedAutoLiteRtLmBackend()}',
      );
    } finally {
      service.dispose();
    }
  });

  test('reports platform default backend diagnostics before load', () {
    final service = LiteRtLmService();

    try {
      final expectedBackend = _expectedAutoLiteRtLmBackend();
      expect(service.getActiveBackendName(), 'LiteRT-LM $expectedBackend');
      expect(
        service.getResolvedGpuLayers(),
        expectedBackend == 'cpu' ? 0 : ModelParams.maxGpuLayers,
      );
    } finally {
      service.dispose();
    }
  });

  test('loads a bundle by its header whatever its file name', () async {
    final client = _FakeLiteRtLmRuntimeClient();
    final links = await Directory('${tempDir.path}/links').create();
    final service = LiteRtLmService(
      clientFactory: () => client,
      linkParentDirectory: links,
    );
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);
    final extensionless = File('${tempDir.path}/download');
    await extensionless.writeAsString('LITERTLM fake model');
    final ggufContent = File('${tempDir.path}/mislabelled.litertlm');
    await ggufContent.writeAsString('GGUF fake model');
    final unknownContent = File('${tempDir.path}/blob');
    await unknownContent.writeAsString('fake model');

    try {
      await expectLater(
        service.loadModel(ggufContent.path, params),
        throwsArgumentError,
      );
      await expectLater(
        service.loadModel(unknownContent.path, params),
        throwsArgumentError,
      );
      expect(links.listSync(), isEmpty);

      final model = await service.loadModel(extensionless.path, params);
      expect(service.getMetadata(model)['general.name'], 'download');
      final context = service.createContext(model, params);
      final pending = service.generateChat(context, const [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
      ], const GenerationParams(maxTokens: 8)).toList();
      await client.generateStarted.future;
      await client.generated.close();
      await pending;

      final runtimePath = client.lastModelPath!;
      expect(runtimePath, endsWith('.litertlm'));
      expect(File(runtimePath).parent.parent.path, links.path);
      expect(await Link(runtimePath).target(), extensionless.absolute.path);

      final reloaded = await service.loadModel(extensionless.path, params);
      expect(Link(runtimePath).existsSync(), isFalse);
      expect(links.listSync(), hasLength(1));

      service.freeModel(reloaded);
      expect(links.listSync(), isEmpty);

      await service.loadModel(extensionless.path, params);
      expect(links.listSync(), hasLength(1));
      await service.loadModel(modelFile.path, params);
      expect(links.listSync(), isEmpty);

      await service.loadModel(extensionless.path, params);
      service.dispose();
      expect(links.listSync(), isEmpty);
      expect(extensionless.existsSync(), isTrue);
    } finally {
      service.dispose();
    }
  }, testOn: '!windows');

  Future<void> startEngine(
    LiteRtLmService service,
    _FakeLiteRtLmRuntimeClient client,
    int model,
    ModelParams params, {
    GenerationParams generation = const GenerationParams(maxTokens: 8),
  }) async {
    final context = service.createContext(model, params);
    final pending = service.generateChat(context, const [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
    ], generation).toList();
    await client.generateStarted.future;
    await client.generated.close();
    await pending;
  }

  for (final (useTempCacheDir, configured) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    test('linked bundle cache directory, temp default $useTempCacheDir, '
        'configured $configured', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        linkParentDirectory: await Directory('${tempDir.path}/links').create(),
        useTempCacheDir: useTempCacheDir,
      );
      final models = await Directory('${tempDir.path}/models').create();
      final extensionless = File('${models.path}/download');
      await extensionless.writeAsString('LITERTLM fake model');
      final configuredDir = '${tempDir.path}/cache';
      final params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        liteRtLmCacheDir: configured ? configuredDir : null,
      );

      try {
        final model = await service.loadModel(extensionless.path, params);
        await startEngine(service, client, model, params);

        expect(client.lastModelPath, isNot(extensionless.path));
        expect(
          client.lastCacheDir,
          configured
              ? configuredDir
              : useTempCacheDir
              ? '${Directory.systemTemp.path}/llamadart_litert_lm'
              : models.absolute.path,
        );
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');
  }

  test('keeps no cache directory for an unlinked bundle by default', () async {
    final client = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(
      clientFactory: () => client,
      useTempCacheDir: false,
    );
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);

    try {
      final model = await service.loadModel(modelFile.path, params);
      await startEngine(service, client, model, params);

      expect(client.lastModelPath, modelFile.path);
      expect(client.lastCacheDir, isNull);
    } finally {
      service.dispose();
    }
  });

  /// A `.litertlm` bundle in a directory the process cannot write, with the
  /// GPU caches of its text model when [caches] is set, or null when this
  /// user writes such a directory anyway.
  Future<File?> readOnlyBundle({bool caches = false}) async {
    final models = await Directory('${tempDir.path}/models').create();
    final bundle = File('${models.path}/model.litertlm');
    await bundle.writeAsString('LITERTLM fake model');
    if (caches) writeLiteRtLmGpuTextCaches(bundle);
    if (!makeReadOnly(models)) {
      markTestSkipped('This user writes a directory without write permission.');
      return null;
    }
    return bundle;
  }

  for (final device in [ComputeDevice.cpu, ComputeDevice.gpu]) {
    for (final caches in [false, true]) {
      final uncached = device == ComputeDevice.gpu && !caches;
      final cpu = device == ComputeDevice.cpu;
      test('an unlinked bundle in a directory the process cannot write '
          '${caches ? 'with' : 'without'} GPU caches runs '
          '${uncached
              ? 'uncached'
              : cpu
              ? 'on the temp cache directory'
              : 'on the runtime cache default'} on '
          '${device.name}', () async {
        if (device == ComputeDevice.gpu &&
            !liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
          markTestSkipped('No LiteRT-LM GPU backend on this platform.');
          return;
        }
        final bundle = await readOnlyBundle(caches: caches);
        if (bundle == null) return;
        final entries = bundle.parent.listSync().map((e) => e.path).toSet();
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(
          clientFactory: () => client,
          useTempCacheDir: false,
        );
        try {
          final params = ModelParams(device: device);
          final model = await service.loadModel(bundle.path, params);
          await startEngine(service, client, model, params);

          expect(client.lastModelPath, bundle.path);
          expect(
            client.lastCacheDir,
            uncached
                ? ':nocache'
                : cpu
                ? '${suiteTemp().path}/${liteRtLmFallbackCacheDirectoryName()}'
                : isNull,
          );
          expect(bundle.parent.listSync().map((e) => e.path).toSet(), entries);
        } finally {
          service.dispose();
        }
      }, testOn: '!windows');
    }
  }

  group('a CPU engine in a directory the process cannot write', () {
    final records = <LlamaLogRecord>[];
    String tempCache() =>
        '${suiteTemp().path}/${liteRtLmFallbackCacheDirectoryName()}';

    void removeTempCache() {
      final path = tempCache();
      switch (FileSystemEntity.typeSync(path, followLinks: false)) {
        case FileSystemEntityType.link:
          Link(path).deleteSync();
        case FileSystemEntityType.file:
          File(path).deleteSync();
        case FileSystemEntityType.directory:
          Process.runSync('chmod', ['-R', 'u+w', path]);
          Directory(path).deleteSync(recursive: true);
        default:
          break;
      }
    }

    setUp(() {
      removeTempCache();
      records.clear();
      LlamaLogger.instance.setLevel(LlamaLogLevel.warn);
      LlamaLogger.instance.setHandler(records.add);
    });

    tearDown(() {
      removeTempCache();
      LlamaLogger.instance.setLevel(LlamaLogLevel.none);
      LlamaLogger.instance.setHandler(null);
    });

    test('keeps the runtime default when its XNNPACK weight cache is '
        'already next to the bundle', () async {
      final models = await Directory('${tempDir.path}/models').create();
      final bundle = File('${models.path}/model.litertlm');
      await bundle.writeAsString('LITERTLM fake model');
      final stat = bundle.statSync();
      final seconds = stat.modified.millisecondsSinceEpoch ~/ 1000;
      File(
        '${bundle.absolute.path}_${seconds}_${stat.size}'
        '$liteRtLmXnnpackCacheSuffix',
      ).writeAsStringSync('cache');
      if (!makeReadOnly(models)) {
        markTestSkipped(
          'This user writes a directory without write permission.',
        );
        return;
      }
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, client, model, params);

        expect(client.lastCacheDir, isNull);
        expect(records, isEmpty);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('gets the temp cache directory for a linked bundle', () async {
      final models = await Directory('${tempDir.path}/models').create();
      final extensionless = File('${models.path}/download');
      await extensionless.writeAsString('LITERTLM fake model');
      if (!makeReadOnly(models)) {
        markTestSkipped(
          'This user writes a directory without write permission.',
        );
        return;
      }
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        linkParentDirectory: await Directory('${tempDir.path}/links').create(),
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(extensionless.path, params);
        await startEngine(service, client, model, params);

        expect(client.lastModelPath, isNot(extensionless.path));
        expect(client.lastCacheDir, tempCache());
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('keeps an explicit :nocache and warns about the cost', () async {
      final bundle = await readOnlyBundle();
      if (bundle == null) return;
      final rejectedCache = File(tempCache())..writeAsStringSync('keep');
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(
          device: ComputeDevice.cpu,
          liteRtLmCacheDir: liteRtLmNoCacheDirectory,
        );
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, client, model, params);

        expect(client.lastCacheDir, ':nocache');
        expect(records, hasLength(1));
        expect(records.single.level, LlamaLogLevel.warn);
        expect(records.single.message, contains('weight cache'));
        expect(
          records.single.message,
          isNot(contains('skipped its temporary CPU cache directory')),
        );
        expect(rejectedCache.readAsStringSync(), 'keep');
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    Future<void> expectUncachedFallback(
      Future<void> Function(Directory tempCacheDir) arrange,
      Matcher expectedReason,
    ) async {
      final bundle = await readOnlyBundle();
      if (bundle == null) return;
      await arrange(Directory(tempCache()));
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, client, model, params);

        expect(client.lastCacheDir, ':nocache');
        expect(records.map((record) => record.message), [
          allOf(
            contains('skipped its temporary CPU cache directory'),
            contains(tempCache()),
            expectedReason,
            contains('weight cache'),
          ),
        ]);
      } finally {
        service.dispose();
      }
    }

    test('creates the temp cache directory private to the user', () async {
      final bundle = await readOnlyBundle();
      if (bundle == null) return;
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, client, model, params);

        expect(FileStat.statSync(tempCache()).mode & 511, 448);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('runs uncached when the temp cache directory is open to other '
        'users', () async {
      await expectUncachedFallback((dir) async {
        dir.createSync();
        Process.runSync('chmod', ['0777', dir.path]);
      }, allOf(contains('mode 0777 instead of 0700'), contains('remove it')));
    }, testOn: '!windows');

    test('runs uncached when the temp cache directory has mode 0500', () async {
      await expectUncachedFallback((dir) async {
        dir.createSync();
        Process.runSync('chmod', ['0500', dir.path]);
      }, contains('mode 0500 instead of 0700'));
    }, testOn: '!windows');

    test('runs uncached when the temp cache directory is a symlink', () async {
      await expectUncachedFallback((dir) async {
        final target = await Directory('${tempDir.path}/elsewhere').create();
        Process.runSync('chmod', ['0700', target.path]);
        await Link(dir.path).create(target.path);
      }, allOf(contains('symbolic link'), contains('remove the link itself')));
    }, testOn: '!windows');

    test('runs uncached when the temp cache path is a file', () async {
      await expectUncachedFallback((dir) async {
        File(dir.path).writeAsStringSync('keep');
      }, contains('not a directory (file)'));
      expect(File(tempCache()).readAsStringSync(), 'keep');
    }, testOn: '!windows');

    test('prunes program caches in the temp cache directory', () async {
      final bundle = await readOnlyBundle();
      if (bundle == null) return;
      final dir = Directory(tempCache())..createSync();
      Process.runSync('chmod', ['0700', dir.path]);
      final stale = File(
        '${dir.path}/other.litertlm_1_2_mldrift_program_cache.bin',
      )..writeAsBytesSync(List<int>.filled(64, 0));
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(
          device: ComputeDevice.cpu,
          liteRtLmMaxProgramCacheBytes: 0,
        );
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, client, model, params);

        expect(client.lastCacheDir, tempCache());
        expect(stale.existsSync(), isFalse);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('leases the temp cache directory while the engine runs', () async {
      final bundle = await readOnlyBundle();
      if (bundle == null) return;
      final client = _FakeLiteRtLmRuntimeClient();
      List<String>? leasesAtInitialize;
      client.onInitialize = () => leasesAtInitialize = [
        for (final entry in Directory(tempCache()).listSync())
          if (entry.uri.pathSegments.last.startsWith(liteRtLmCacheLeasePrefix))
            entry.path,
      ];
      final service = LiteRtLmService(
        clientFactory: () => client,
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, client, model, params);

        expect(client.lastCacheDir, tempCache());
        expect(leasesAtInitialize, isNotEmpty);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');
  });

  test('an unlinked bundle in a directory the process cannot write runs a '
      'speculative GPU engine uncached despite its text GPU caches', () async {
    if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
      markTestSkipped('No LiteRT-LM GPU backend on this platform.');
      return;
    }
    final bundle = await readOnlyBundle(caches: true);
    if (bundle == null) return;
    final client = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(
      clientFactory: () => client,
      useTempCacheDir: false,
    );
    try {
      const params = ModelParams(device: ComputeDevice.gpu);
      final model = await service.loadModel(bundle.path, params);
      await startEngine(
        service,
        client,
        model,
        params,
        generation: const GenerationParams(
          maxTokens: 8,
          speculativeDecoding: true,
        ),
      );

      expect(client.lastSpeculativeDecoding, isTrue);
      expect(client.lastCacheDir, ':nocache');
    } finally {
      service.dispose();
    }
  }, testOn: '!windows');

  test('an unlinked bundle in a directory the process cannot write retries a '
      'GPU engine uncached when the runtime rejects its caches', () async {
    if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
      markTestSkipped('No LiteRT-LM GPU backend on this platform.');
      return;
    }
    final bundle = await readOnlyBundle(caches: true);
    if (bundle == null) return;
    final rejected = _FakeLiteRtLmRuntimeClient(
      initializeError: LiteRtLmEngineCreateError('bad cache.'),
    );
    final uncached = _FakeLiteRtLmRuntimeClient();
    final clients = [rejected, uncached];
    var nextClient = 0;
    final service = LiteRtLmService(
      clientFactory: () => clients[nextClient++],
      useTempCacheDir: false,
    );
    try {
      const params = ModelParams(device: ComputeDevice.gpu);
      final model = await service.loadModel(bundle.path, params);
      await startEngine(service, uncached, model, params);

      expect(nextClient, 2);
      expect(rejected.lastCacheDir, isNull);
      expect(rejected.disposeCount, 1);
      expect(uncached.lastCacheDir, ':nocache');
      expect(uncached.lastBackend, 'gpu');
    } finally {
      service.dispose();
    }
  }, testOn: '!windows');

  test('an unlinked bundle in a directory the process cannot write reports '
      'the first GPU engine error when the uncached retry fails too', () async {
    if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
      markTestSkipped('No LiteRT-LM GPU backend on this platform.');
      return;
    }
    final bundle = await readOnlyBundle(caches: true);
    if (bundle == null) return;
    final clients = [
      _FakeLiteRtLmRuntimeClient(
        initializeError: LiteRtLmEngineCreateError('bad cache.'),
      ),
      _FakeLiteRtLmRuntimeClient(
        initializeError: LiteRtLmEngineCreateError('no gpu.'),
      ),
    ];
    var nextClient = 0;
    final service = LiteRtLmService(
      clientFactory: () => clients[nextClient++],
      useTempCacheDir: false,
    );
    try {
      const params = ModelParams(device: ComputeDevice.gpu);
      final model = await service.loadModel(bundle.path, params);
      service.createContext(model, params);

      await expectLater(
        service.tokenize(model, 'hi', true),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(contains('bad cache.'), isNot(contains('no gpu.'))),
          ),
        ),
      );
      expect(nextClient, 2);
      expect(clients.last.lastCacheDir, ':nocache');
    } finally {
      service.dispose();
    }
  }, testOn: '!windows');

  group('iOS GPU signature compaction', () {
    const signatures = [
      'prefill_1024',
      'prefill_512',
      'prefill_256',
      'prefill_128',
      'prefill_64',
      'prefill_32',
      'prefill_16',
      'prefill_8',
      'prefill_4',
      'prefill_2',
      'prefill_1',
      'decode',
    ];
    const selected = ['prefill_1', 'decode'];
    final records = <LlamaLogRecord>[];
    late List<_SignatureRuntimeClient> attempts;
    late int reads;

    setUp(() {
      debugLiteRtLmAbiOverride = Abi.macosArm64;
      attempts = [];
      reads = 0;
      records.clear();
      LlamaLogger.instance.setLevel(LlamaLogLevel.info);
      LlamaLogger.instance.setHandler(records.add);
    });

    tearDown(() {
      debugLiteRtLmAbiOverride = null;
      LlamaLogger.instance.setLevel(LlamaLogLevel.none);
      LlamaLogger.instance.setHandler(null);
    });

    LiteRtLmService createService({
      bool? compact = true,
      List<String> keys = signatures,
      Object? Function(_SignatureRuntimeClient)? rejection,
    }) {
      final service = LiteRtLmService(
        compactGpuSignatures: compact,
        readBundleTextSignatures: (_) {
          reads++;
          return keys;
        },
        runtimeClientFactory: () => _SignatureRuntimeClient((attempt) {
          attempts.add(attempt);
          return rejection?.call(attempt);
        }),
        useTempCacheDir: false,
      );
      addTearDown(service.dispose);
      return service;
    }

    for (final device in [ComputeDevice.gpu, ComputeDevice.auto]) {
      test('$device selects and logs the smallest GPU prefill step', () async {
        final service = createService();
        final params = ModelParams(device: device);
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);
        await service.tokenize(model, 'hi', true);
        expect(attempts.single.backend, 'gpu');
        expect(attempts.single.selectedSignatures, selected);
        expect(reads, 1);
        expect(
          records,
          contains(
            isA<LlamaLogRecord>()
                .having((record) => record.level, 'level', LlamaLogLevel.info)
                .having(
                  (record) => record.message,
                  'message',
                  allOf(contains('prefill_1, decode'), contains('12')),
                ),
          ),
        );
      });
    }

    for (final (device, compact, keys, expectedReads) in [
      (ComputeDevice.gpu, false, signatures, 0),
      (ComputeDevice.cpu, true, signatures, 0),
      (ComputeDevice.gpu, true, ['prefill_128', 'decode'], 1),
    ]) {
      test(
        '$device with compaction=$compact and ${keys.length} keys keeps runtime defaults',
        () async {
          final service = createService(compact: compact, keys: keys);
          final params = ModelParams(device: device);
          final model = await service.loadModel(modelFile.path, params);
          service.createContext(model, params);
          await service.tokenize(model, 'hi', true);
          expect(attempts.single.backend, device.name);
          expect(attempts.single.selectedSignatures, isNull);
          expect(reads, expectedReads);
        },
      );
    }

    test('defaults to signature compaction only on iOS', () async {
      final service = createService(compact: null);
      const params = ModelParams(device: ComputeDevice.gpu);
      final model = await service.loadModel(modelFile.path, params);
      service.createContext(model, params);
      await service.tokenize(model, 'hi', true);
      expect(
        attempts.single.selectedSignatures,
        Platform.isIOS ? selected : null,
      );
      expect(reads, Platform.isIOS ? 1 : 0);
    });

    for (final vision in [true, false]) {
      test(
        'keeps full signatures with ${vision ? 'vision' : 'audio'} and compacts a text-only engine',
        () async {
          final service = createService();
          const params = ModelParams(device: ComputeDevice.gpu);
          const generation = GenerationParams(maxTokens: 1);
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);
          const text = LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text: 'hi',
          );
          final bytes = Uint8List.fromList([1, 2, 3]);
          final media = LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              if (vision)
                LlamaImageContent(bytes: bytes)
              else
                LlamaAudioContent(bytes: bytes),
            ],
          );

          await service.generateChat(context, [
            media,
          ], generation).drain<void>();
          expect(attempts.single.backend, 'gpu');
          expect(attempts.single.visionBackend, vision ? 'gpu' : null);
          expect(attempts.single.audioBackend, vision ? null : 'gpu');
          expect(attempts.single.selectedSignatures, isNull);
          expect(reads, 0);

          await service.generateChat(context, [text], generation).drain<void>();
          expect(attempts, hasLength(2));
          expect(attempts.last.backend, 'gpu');
          expect(attempts.last.visionBackend, isNull);
          expect(attempts.last.audioBackend, isNull);
          expect(attempts.last.selectedSignatures, selected);
          expect(reads, 1);
        },
      );
    }

    test(
      'does not compact when native speculative decoding is enabled',
      () async {
        final service = createService();
        const params = ModelParams(device: ComputeDevice.gpu);
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        await service.tokenize(model, 'hi', true);
        expect(service.bundleCapabilities()?.speculativeDecoding, isTrue);
        await service
            .generate(
              context,
              'hi',
              const GenerationParams(
                maxTokens: 1,
                speculativeDecodingConfig: SpeculativeDecodingConfig.mtp(),
              ),
            )
            .drain<void>();
        expect(attempts.map((attempt) => attempt.backend), ['gpu', 'gpu']);
        expect(attempts.map((attempt) => attempt.speculativeDecoding), [
          false,
          true,
        ]);
        expect(attempts.map((attempt) => attempt.selectedSignatures), [
          selected,
          null,
        ]);
        expect(reads, 1);
      },
    );

    final missingSetter = LlamaUnsupportedException(
      'Missing selected signatures setter.',
    );
    Object? rejectSelection(_SignatureRuntimeClient attempt) =>
        attempt.selectedSignatures == null ? null : missingSetter;

    test(
      'auto retries on CPU without the compact list when the setter is missing',
      () async {
        final service = createService(rejection: rejectSelection);
        const params = ModelParams(device: ComputeDevice.auto);
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        await service.tokenize(model, 'hi', true);
        expect(attempts.map((attempt) => attempt.backend), ['gpu', 'cpu']);
        expect(attempts.map((attempt) => attempt.selectedSignatures), [
          selected,
          null,
        ]);
        expect(reads, 1);
        expect(
          service
              .getLoadReport(context)!
              .adjustments
              .map((adjustment) => adjustment.kind),
          [api.LlamaLoadAdjustmentKind.gpuEngineFallback],
        );
      },
    );

    test(
      'explicit GPU surfaces the missing setter error before a retry',
      () async {
        final service = createService(rejection: rejectSelection);
        const params = ModelParams(device: ComputeDevice.gpu);
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);
        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(same(missingSetter)),
        );
        expect(attempts.single.backend, 'gpu');
        expect(attempts.single.selectedSignatures, selected);
      },
    );

    test('keeps compact signatures across the uncached GPU retry', () async {
      final bundle = await readOnlyBundle(caches: true);
      if (bundle == null) return;
      final service = createService(
        rejection: (attempt) => attempt.cacheDir == null
            ? LiteRtLmEngineCreateError('bad cache.')
            : null,
      );
      const params = ModelParams(device: ComputeDevice.gpu);
      final model = await service.loadModel(bundle.path, params);
      service.createContext(model, params);
      await service.tokenize(model, 'hi', true);
      expect(attempts.map((attempt) => attempt.backend), ['gpu', 'gpu']);
      expect(attempts.map((attempt) => attempt.cacheDir), [null, ':nocache']);
      expect(attempts.map((attempt) => attempt.selectedSignatures), [
        selected,
        selected,
      ]);
      expect(reads, 1);
    }, testOn: '!windows');
  });

  group('ComputeDevice.auto GPU engine fallback', () {
    final records = <LlamaLogRecord>[];

    setUp(() {
      records.clear();
      LlamaLogger.instance.setLevel(LlamaLogLevel.warn);
      LlamaLogger.instance.setHandler(records.add);
    });

    tearDown(() {
      LlamaLogger.instance.setLevel(LlamaLogLevel.none);
      LlamaLogger.instance.setHandler(null);
    });

    bool skipWithoutGpu() {
      if (liteRtLmNativeGpuSupportedOnCurrentPlatform()) return false;
      markTestSkipped('No LiteRT-LM GPU backend on this platform.');
      return true;
    }

    void expectOneFallbackWarning(Object gpuError) {
      expect(records, hasLength(1));
      expect(records.single.level, LlamaLogLevel.warn);
      expect(
        records.single.message,
        allOf(
          contains('ComputeDevice.auto'),
          contains('GPU engine'),
          contains('retrying on the CPU'),
          contains('ComputeDevice.cpu'),
        ),
      );
      expect(records.single.error, same(gpuError));
    }

    group('Android platform default', () {
      setUp(() {
        debugLiteRtLmIsAndroidOverride = true;
        debugLiteRtLmAbiOverride = Abi.androidArm64;
      });

      tearDown(() {
        debugLiteRtLmIsAndroidOverride = null;
        debugLiteRtLmAbiOverride = null;
      });

      test('auto retries a failed GPU engine on CPU and reports it', () async {
        const params = LiteRtLmModelParams(
          device: ComputeDevice.auto,
          numberOfThreads: 4,
          prefillChunkSize: 128,
        );
        final error = LiteRtLmEngineCreateError('delegate init failed');
        final gpu = _FakeLiteRtLmRuntimeClient(initializeError: error);
        final cpu = _FakeLiteRtLmRuntimeClient();
        final clients = [gpu, cpu];
        var attempts = 0;
        final service = LiteRtLmService(
          clientFactory: () => clients[attempts++],
          useTempCacheDir: false,
        );
        addTearDown(service.dispose);

        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        expect(service.getLoadReport(context)!.device, ComputeDevice.gpu);
        await service.tokenize(model, 'hi', true);

        expect(attempts, 2);
        expect(gpu.lastBackend, liteRtLmGpuBackend);
        expect(gpu.lastNumberOfThreads, isNull);
        expect(gpu.lastPrefillChunkSize, isNull);
        expect(cpu.lastBackend, liteRtLmCpuBackend);
        expect(cpu.lastNumberOfThreads, 4);
        expect(cpu.lastPrefillChunkSize, 128);
        final report = service.getLoadReport(context)!;
        expect(report.requestedDevice, ComputeDevice.auto);
        expect(report.device, ComputeDevice.cpu);
        expect(report.isProvisional, isFalse);
        expect(report.adjustments.map((adjustment) => adjustment.kind), [
          api.LlamaLoadAdjustmentKind.gpuEngineFallback,
        ]);
        expectOneFallbackWarning(error);
      });

      test('explicit CPU skips GPU and forwards CPU tuning', () async {
        const params = LiteRtLmModelParams(
          device: ComputeDevice.cpu,
          numberOfThreads: 4,
          prefillChunkSize: 128,
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(
          clientFactory: () => client,
          useTempCacheDir: false,
        );
        addTearDown(service.dispose);

        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        await service.tokenize(model, 'hi', true);

        expect(client.lastBackend, liteRtLmCpuBackend);
        expect(client.lastNumberOfThreads, 4);
        expect(client.lastPrefillChunkSize, 128);
        final report = service.getLoadReport(context)!;
        expect(report.requestedDevice, ComputeDevice.cpu);
        expect(report.device, ComputeDevice.cpu);
        expect(report.threads, 4);
        expect(report.adjustments, isEmpty);
        expect(records, isEmpty);
      });
    });

    test('explicit GPU ignores the LiteRT-LM thread count', () async {
      if (skipWithoutGpu()) return;
      const params = ModelParams(device: ComputeDevice.gpu, numberOfThreads: 4);
      final gpu = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => gpu);
      addTearDown(service.dispose);

      final model = await service.loadModel(modelFile.path, params);
      await startEngine(service, gpu, model, params);

      expect(gpu.lastBackend, 'gpu');
      expect(gpu.lastNumberOfThreads, isNull);
    });

    test(
      'load report stays provisional through the GPU attempt and CPU retry',
      () async {
        if (skipWithoutGpu()) return;
        const params = ModelParams(
          preferredBackend: GpuBackend.metal,
          numberOfThreads: 4,
        );
        final gpu = _FakeLiteRtLmRuntimeClient(
          blockInitialize: true,
          initializeError: LiteRtLmEngineCreateError('delegate init failed.'),
        );
        final cpu = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
        final clients = [gpu, cpu, _FakeLiteRtLmRuntimeClient()].iterator;
        final service = LiteRtLmService(
          clientFactory: () {
            clients.moveNext();
            return clients.current;
          },
          useTempCacheDir: false,
        );
        addTearDown(service.dispose);
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        expect(service.getLoadReport(context)!.isProvisional, isTrue);

        final tokenization = service.tokenize(model, 'hi', true);
        try {
          await gpu.initializeStarted.future;
          final pendingGpu = service.getLoadReport(context)!;
          expect(pendingGpu.isProvisional, isTrue);
          expect(pendingGpu.device, ComputeDevice.gpu);
          expect(pendingGpu.threads, isNull);
          gpu.completeInitialize();

          await cpu.initializeStarted.future;
          final pendingRetry = service.getLoadReport(context)!;
          expect(pendingRetry.isProvisional, isTrue);
        } finally {
          gpu.completeInitialize();
          cpu.completeInitialize();
          await tokenization;
        }

        final report = service.getLoadReport(context)!;
        expect(report.isProvisional, isFalse);
        expect(report.device, ComputeDevice.cpu);
        expect(report.threads, 4);
        expect(report.threadsBatch, isNull);
        expect(
          report.adjustments.single.kind,
          api.LlamaLoadAdjustmentKind.gpuEngineFallback,
        );
        expect(report.adjustments.single.message, contains('CPU'));
        service.freeModel(model);
        expect(service.getLoadReport(context), isNull);
        const reloadParams = ModelParams(device: ComputeDevice.cpu);
        final reload = await service.loadModel(modelFile.path, reloadParams);
        final reloadContext = service.createContext(reload, reloadParams);
        expect(service.getLoadReport(reloadContext)!.adjustments, isEmpty);
        expect(service.getLoadReport(reloadContext)!.isProvisional, isTrue);
        await service.tokenize(reload, 'hi', true);
        expect(service.getLoadReport(reloadContext)!.isProvisional, isFalse);
        expect(service.getLoadReport(reloadContext)!.threads, isNull);
      },
    );

    test('a GPU load report omits unapplied threads', () async {
      if (skipWithoutGpu()) return;
      const params = ModelParams(device: ComputeDevice.gpu, numberOfThreads: 4);
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      addTearDown(service.dispose);

      final model = await service.loadModel(modelFile.path, params);
      final context = service.createContext(model, params);
      await service.tokenize(model, 'hi', true);

      final report = service.getLoadReport(context)!;
      expect(report.requestedDevice, ComputeDevice.gpu);
      expect(report.device, ComputeDevice.gpu);
      expect(report.threads, isNull);
      expect(report.threadsBatch, isNull);
      expect(report.adjustments, isEmpty);
      expect(report.isProvisional, isFalse);
    });

    test('auto GPU ignores tuning for other LiteRT-LM backends', () async {
      if (skipWithoutGpu()) return;
      const params = LiteRtLmModelParams(
        preferredBackend: GpuBackend.metal,
        numberOfThreads: 4,
        prefillChunkSize: 128,
        dispatchLibDir: '/vendor/litert-dispatch',
      );
      final gpu = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => gpu);
      addTearDown(service.dispose);

      final model = await service.loadModel(modelFile.path, params);
      await startEngine(service, gpu, model, params);

      expect(gpu.lastBackend, 'gpu');
      expect(gpu.lastNumberOfThreads, isNull);
      expect(gpu.lastPrefillChunkSize, isNull);
      expect(gpu.lastDispatchLibDir, isNull);
      expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
      expect(records, isEmpty);
    });

    for (final (name, params) in [
      (
        'the platform default',
        const LiteRtLmModelParams(numberOfThreads: 4, prefillChunkSize: 128),
      ),
      (
        'a GPU preferredBackend hint',
        const LiteRtLmModelParams(
          preferredBackend: GpuBackend.metal,
          numberOfThreads: 4,
          prefillChunkSize: 128,
        ),
      ),
    ]) {
      test('a GPU engine that fails to start under $name runs on the CPU '
          'with a warning', () async {
        if (skipWithoutGpu()) return;
        if (params.preferredBackend == GpuBackend.auto &&
            liteRtLmDefaultNativeBackendForCurrentPlatform() !=
                liteRtLmGpuBackend) {
          markTestSkipped('ComputeDevice.auto selects the CPU here.');
          return;
        }
        final gpuError = LiteRtLmEngineCreateError('delegate init failed.');
        final gpu = _FakeLiteRtLmRuntimeClient(initializeError: gpuError);
        final cpu = _FakeLiteRtLmRuntimeClient();
        final clients = [gpu, cpu];
        var nextClient = 0;
        final service = LiteRtLmService(
          clientFactory: () => clients[nextClient++],
          useTempCacheDir: false,
        );
        try {
          final model = await service.loadModel(modelFile.path, params);
          expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
          await startEngine(service, cpu, model, params);

          expect(nextClient, 2);
          expect(gpu.lastBackend, 'gpu');
          expect(gpu.lastNumberOfThreads, isNull);
          expect(gpu.lastPrefillChunkSize, isNull);
          expect(gpu.disposeCount, 1);
          expect(cpu.lastBackend, 'cpu');
          expect(cpu.lastNumberOfThreads, 4);
          expect(cpu.lastPrefillChunkSize, 128);
          expect(cpu.lastVisionBackend, isNull);
          expect(cpu.lastAudioBackend, isNull);
          expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
          expect(service.getResolvedGpuLayers(), 0);
          expectOneFallbackWarning(gpuError);

          cpu.tokenizeResult = const [7];
          expect(await service.tokenize(model, 'again', true), [7]);
          expect(nextClient, 2);
        } finally {
          service.dispose();
        }
      });
    }

    for (final preference in [GpuBackend.auto, GpuBackend.metal]) {
      test('recreates a CPU fallback context with unchanged '
          '${preference.name} hints', () async {
        if (skipWithoutGpu()) return;
        if (preference == GpuBackend.auto &&
            liteRtLmDefaultNativeBackendForCurrentPlatform() !=
                liteRtLmGpuBackend) {
          markTestSkipped('ComputeDevice.auto selects the CPU here.');
          return;
        }
        final gpu = _FakeLiteRtLmRuntimeClient(
          initializeError: LiteRtLmEngineCreateError('no gpu.'),
        );
        final cpu = _FakeLiteRtLmRuntimeClient()..tokenizeResult = const [7];
        final recreated = _FakeLiteRtLmRuntimeClient()
          ..tokenizeResult = const [8];
        final clients = [gpu, cpu, recreated];
        var nextClient = 0;
        final service = LiteRtLmService(
          clientFactory: () => clients[nextClient++],
          useTempCacheDir: false,
        );
        try {
          final params = ModelParams(preferredBackend: preference);
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);
          expect(await service.tokenize(model, 'first', true), [7]);
          expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
          service.freeContext(context);
          for (final explicit in [
            const ModelParams(device: ComputeDevice.gpu),
            const ModelParams(device: ComputeDevice.npu),
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.npu),
          ]) {
            expect(
              () => service.createContext(model, explicit),
              throwsA(
                anyOf(isA<ArgumentError>(), isA<LlamaUnsupportedException>()),
              ),
            );
          }
          final cpuContext = service.createContext(
            model,
            const ModelParams(device: ComputeDevice.cpu, gpuLayers: 0),
          );
          service.freeContext(cpuContext);
          final second = service.createContext(model, params);
          expect(second, isNot(context));
          expect(await service.tokenize(model, 'second', true), [8]);
          expect(nextClient, 3);
          expect(gpu.lastBackend, 'gpu');
          expect(cpu.lastBackend, 'cpu');
          expect(cpu.disposeCount, 1);
          expect(recreated.lastBackend, 'cpu');
          expect(records, hasLength(1));
          service.freeContext(second);
          final cpuModel = await service.loadModel(
            modelFile.path,
            const ModelParams(gpuLayers: 0),
          );
          expect(
            () => service.createContext(
              cpuModel,
              const ModelParams(preferredBackend: GpuBackend.metal),
            ),
            throwsArgumentError,
          );
        } finally {
          service.dispose();
        }
      });
    }

    test('the CPU retry recomputes the cache directory for a CPU '
        'engine', () async {
      if (skipWithoutGpu()) return;
      final bundle = await readOnlyBundle();
      if (bundle == null) return;
      final gpuError = LiteRtLmEngineCreateError('no gpu.');
      final gpu = _FakeLiteRtLmRuntimeClient(initializeError: gpuError);
      final cpu = _FakeLiteRtLmRuntimeClient();
      final clients = [gpu, cpu];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(preferredBackend: GpuBackend.metal);
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, cpu, model, params);

        expect(nextClient, 2);
        expect(gpu.lastCacheDir, ':nocache');
        expect(cpu.lastBackend, 'cpu');
        expect(
          cpu.lastCacheDir,
          '${suiteTemp().path}/${liteRtLmFallbackCacheDirectoryName()}',
        );
        expectOneFallbackWarning(gpuError);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('the CPU retry locks the temp cache directory it falls back '
        'to', () async {
      if (skipWithoutGpu()) return;
      final bundle = await readOnlyBundle();
      if (bundle == null) return;
      final gpu = _FakeLiteRtLmRuntimeClient(
        initializeError: LiteRtLmEngineCreateError('no gpu.'),
      );
      final cpu = _FakeLiteRtLmRuntimeClient();
      final clients = [gpu, cpu];
      var nextClient = 0;
      final lockedPaths = <String>[];
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
        useTempCacheDir: false,
        cacheCreationLocker: (path, {required throwIfCancelled}) async {
          lockedPaths.add(path);
          return null;
        },
      );
      try {
        const params = ModelParams(preferredBackend: GpuBackend.metal);
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, cpu, model, params);

        expect(cpu.lastBackend, 'cpu');
        expect(lockedPaths, [
          liteRtLmCacheCreationLockPath(
            '${suiteTemp().path}/${liteRtLmFallbackCacheDirectoryName()}',
            'model.litertlm',
          ),
        ]);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('a load cancelled while the CPU retry waits for the temp cache '
        'lock surfaces the cancellation', () async {
      if (skipWithoutGpu()) return;
      final bundle = await readOnlyBundle();
      if (bundle == null) return;
      final gpu = _FakeLiteRtLmRuntimeClient(
        initializeError: LiteRtLmEngineCreateError('no gpu.'),
      );
      final clients = [gpu, _FakeLiteRtLmRuntimeClient()];
      var nextClient = 0;
      late final LiteRtLmService service;
      service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
        useTempCacheDir: false,
        cacheCreationLocker: (path, {required throwIfCancelled}) async {
          if (path.contains(liteRtLmFallbackCacheDirectoryName())) {
            service.cancelGeneration();
            throwIfCancelled();
          }
          return null;
        },
      );
      try {
        const params = ModelParams(preferredBackend: GpuBackend.metal);
        final model = await service.loadModel(bundle.path, params);
        service.createContext(model, params);

        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(
            isA<LlamaInferenceException>().having(
              (e) => e.message,
              'message',
              contains('cancelled'),
            ),
          ),
        );
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('the CPU retry after a working GPU audio engine runs the vision '
        'and audio executors on the CPU', () async {
      if (skipWithoutGpu()) return;
      final gpuAudio = _FakeLiteRtLmRuntimeClient();
      final gpuError = StateError('GPU engine is incompatible');
      final gpu = _FakeLiteRtLmRuntimeClient(initializeError: gpuError);
      final gpuWithCpuAudio = _FakeLiteRtLmRuntimeClient(
        initializeError: StateError('GPU vision executor is incompatible'),
      );
      final cpu = _FakeLiteRtLmRuntimeClient();
      final recreated = _FakeLiteRtLmRuntimeClient();
      final clients = [gpuAudio, gpu, gpuWithCpuAudio, cpu, recreated];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
        useTempCacheDir: false,
      );
      final imageFile = File('${tempDir.path}/fallback-image.png');
      await imageFile.writeAsBytes(const <int>[
        0x89,
        0x50,
        0x4e,
        0x47,
        0x0d,
        0x0a,
        0x1a,
        0x0a,
      ]);
      List<LlamaChatMessage> media(int images) => [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            const LlamaTextContent('Describe the image and audio.'),
            for (var i = 0; i < images; i++)
              LlamaImageContent(path: imageFile.path),
            LlamaAudioContent(bytes: Uint8List.fromList(const <int>[1, 2, 3])),
          ],
        ),
      ];
      try {
        const params = ModelParams(preferredBackend: GpuBackend.metal);
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        final audioOnly = service
            .generateChat(
              context,
              media(0),
              const GenerationParams(maxTokens: 8),
            )
            .toList();
        await gpuAudio.generateStarted.future;
        await gpuAudio.generated.close();
        await audioOnly;
        expect(gpuAudio.lastBackend, 'gpu');
        expect(gpuAudio.lastAudioBackend, 'gpu');

        final chunks = service
            .generateChat(
              context,
              media(1),
              const GenerationParams(maxTokens: 8),
            )
            .toList();
        await cpu.generateStarted.future;
        await cpu.generated.close();
        await chunks;

        expect(gpu.lastBackend, 'gpu');
        expect(gpu.lastVisionBackend, 'gpu');
        expect(gpu.lastAudioBackend, 'gpu');
        expect(gpuWithCpuAudio.lastBackend, 'gpu');
        expect(gpuWithCpuAudio.lastAudioBackend, 'cpu');
        expect(cpu.lastBackend, 'cpu');
        expect(cpu.lastVisionBackend, 'cpu');
        expect(cpu.lastAudioBackend, 'cpu');
        expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
        expectOneFallbackWarning(gpuError);

        final again = service
            .generateChat(
              context,
              media(2),
              const GenerationParams(maxTokens: 8),
            )
            .toList();
        await recreated.generateStarted.future;
        await recreated.generated.close();
        await again;

        expect(nextClient, 5);
        expect(recreated.lastBackend, 'cpu');
        expect(recreated.lastVisionBackend, 'cpu');
        expect(recreated.lastAudioBackend, 'cpu');
        expect(records, hasLength(1));
      } finally {
        service.dispose();
      }
    });

    for (final (name, gpuError, cpuError, matcher)
        in <(String, Object, Object, Matcher Function(Object gpuError))>[
          (
            'an engine creation error',
            LiteRtLmEngineCreateError('delegate init failed.'),
            LiteRtLmEngineCreateError('cpu init failed.'),
            (_) => isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              'delegate init failed.',
            ),
          ),
          (
            'another error',
            StateError('GPU state is broken'),
            StateError('CPU state is broken'),
            same,
          ),
        ]) {
      test('a failed CPU retry rethrows the GPU error for $name', () async {
        if (skipWithoutGpu()) return;
        final clients = [
          _FakeLiteRtLmRuntimeClient(initializeError: gpuError),
          _FakeLiteRtLmRuntimeClient(initializeError: cpuError),
        ];
        var nextClient = 0;
        final service = LiteRtLmService(
          clientFactory: () => clients[nextClient++],
          useTempCacheDir: false,
        );
        try {
          const params = ModelParams(preferredBackend: GpuBackend.metal);
          final model = await service.loadModel(modelFile.path, params);
          service.createContext(model, params);

          await expectLater(
            service.tokenize(model, 'hi', true),
            throwsA(matcher(gpuError)),
          );
          expect(nextClient, 2);
          expect(clients.first.lastBackend, 'gpu');
          expect(clients.last.lastBackend, 'cpu');
          expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
          expectOneFallbackWarning(gpuError);
        } finally {
          service.dispose();
        }
      });
    }

    // A failed GPU and CPU pair is not remembered, so a cause the caller can
    // clear, such as an unwritable cache directory, needs no reload (#1458).
    test('the next call after a failed CPU retry tries the GPU and the CPU '
        'again', () async {
      if (skipWithoutGpu()) return;
      final gpuError = LiteRtLmEngineCreateError('no gpu.');
      final retryGpuError = LiteRtLmEngineCreateError('still no gpu.');
      final clients = [
        _FakeLiteRtLmRuntimeClient(initializeError: gpuError),
        _FakeLiteRtLmRuntimeClient(
          initializeError: LiteRtLmEngineCreateError('no cpu.'),
        ),
        _FakeLiteRtLmRuntimeClient(initializeError: retryGpuError),
        _FakeLiteRtLmRuntimeClient()..tokenizeResult = const [7],
      ];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(preferredBackend: GpuBackend.metal);
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);

        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(isA<LlamaModelException>()),
        );
        expect(await service.tokenize(model, 'again', true), [7]);
        expect(nextClient, 4);
        expect(clients.map((client) => client.lastBackend), [
          'gpu',
          'cpu',
          'gpu',
          'cpu',
        ]);
        expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
        expect(records.map((record) => record.error), [
          same(gpuError),
          same(retryGpuError),
        ]);
      } finally {
        service.dispose();
      }
    });

    for (final (name, loadParams, contextParams, backendOverride, matcher)
        in <(String, ModelParams, ModelParams, String?, Matcher)>[
          (
            'ComputeDevice.gpu',
            const ModelParams(device: ComputeDevice.gpu),
            const ModelParams(device: ComputeDevice.gpu),
            null,
            isA<LlamaUnsupportedException>(),
          ),
          (
            'ComputeDevice.gpu in the context only',
            const ModelParams(preferredBackend: GpuBackend.metal),
            const ModelParams(device: ComputeDevice.gpu),
            null,
            isA<LlamaUnsupportedException>(),
          ),
          (
            'ComputeDevice.gpu at load with an automatic context',
            const ModelParams(device: ComputeDevice.gpu),
            const ModelParams(),
            null,
            isA<LlamaModelException>(),
          ),
          (
            'the deprecated liteRtLmBackend gpu',
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
            null,
            isA<LlamaModelException>(),
          ),
          (
            'the deprecated liteRtLmBackend gpu at load only',
            const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
            const ModelParams(),
            null,
            isA<LlamaModelException>(),
          ),
          (
            'the deprecated liteRtLmBackend gpu in the context only',
            const ModelParams(preferredBackend: GpuBackend.metal),
            const ModelParams(
              preferredBackend: GpuBackend.metal,
              liteRtLmBackend: LiteRtLmBackendPreference.gpu,
            ),
            null,
            isA<LlamaModelException>(),
          ),
          (
            'the deprecated LiteRtLmBackend preferredBackend gpu',
            const ModelParams(),
            const ModelParams(),
            'gpu',
            isA<LlamaModelException>(),
          ),
        ]) {
      test('a GPU engine that fails to start under $name is not retried on '
          'the CPU', () async {
        if (skipWithoutGpu()) return;
        final clients = [
          _FakeLiteRtLmRuntimeClient(
            initializeError: LiteRtLmEngineCreateError('no gpu.'),
          ),
          _FakeLiteRtLmRuntimeClient(),
        ];
        var nextClient = 0;
        final service = LiteRtLmService(
          clientFactory: () => clients[nextClient++],
          useTempCacheDir: false,
        );
        try {
          final model = await service.loadModel(
            modelFile.path,
            loadParams,
            backendOverride: backendOverride,
          );
          service.createContext(model, contextParams);

          await expectLater(
            service.tokenize(model, 'hi', true),
            throwsA(matcher),
          );
          expect(nextClient, 1);
          expect(clients.first.lastBackend, 'gpu');
          expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
          expect(records, isEmpty);
        } finally {
          service.dispose();
        }
      });
    }

    test('a CPU engine that fails to start under ComputeDevice.auto is not '
        'retried', () async {
      final clients = [
        _FakeLiteRtLmRuntimeClient(
          initializeError: LiteRtLmEngineCreateError('no cpu.'),
        ),
        _FakeLiteRtLmRuntimeClient(),
      ];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
        useTempCacheDir: false,
      );
      try {
        const params = ModelParams(gpuLayers: 0);
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);

        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              'no cpu.',
            ),
          ),
        );
        expect(nextClient, 1);
        expect(clients.first.lastBackend, 'cpu');
        expect(records, isEmpty);
      } finally {
        service.dispose();
      }
    });
  });

  group('GPU loads on software Vulkan adapters', () {
    final records = <LlamaLogRecord>[];
    const llvmpipe = LiteRtLmVulkanAdapter(
      name: 'llvmpipe (LLVM 20.1.2, 256 bits)',
      deviceType: vulkanPhysicalDeviceTypeCpu,
    );
    const discreteGpu = LiteRtLmVulkanAdapter(name: 'NVIDIA L4', deviceType: 2);
    const softwareOnly = LiteRtLmVulkanAdapters.devices([llvmpipe]);
    var probes = 0;

    setUp(() {
      records.clear();
      probes = 0;
      LlamaLogger.instance.setLevel(LlamaLogLevel.warn);
      LlamaLogger.instance.setHandler(records.add);
    });

    tearDown(() {
      LlamaLogger.instance.setLevel(LlamaLogLevel.none);
      LlamaLogger.instance.setHandler(null);
    });

    bool skipWithoutGpu() {
      if (liteRtLmNativeGpuSupportedOnCurrentPlatform()) return false;
      markTestSkipped('No LiteRT-LM GPU backend on this platform.');
      return true;
    }

    LiteRtLmService serviceWith(
      _FakeLiteRtLmRuntimeClient client,
      LiteRtLmVulkanAdapters adapters,
    ) => LiteRtLmService(
      clientFactory: () => client,
      useTempCacheDir: false,
      probeGpuAdapters: () {
        probes++;
        return adapters;
      },
    );

    for (final (name, params, backendOverride) in [
      ('ComputeDevice.gpu', const ModelParams(device: ComputeDevice.gpu), null),
      (
        'LiteRtLmBackendPreference.gpu',
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
        null,
      ),
      ('the deprecated gpu backend override', const ModelParams(), 'gpu'),
    ]) {
      test('$name fails to load with a typed error', () async {
        if (skipWithoutGpu()) return;
        final client = _FakeLiteRtLmRuntimeClient();
        final service = serviceWith(client, softwareOnly);
        try {
          await expectLater(
            service.loadModel(
              modelFile.path,
              params,
              backendOverride: backendOverride,
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                allOf(
                  contains('LiteRT-LM GPU on ${liteRtLmGateAbi()} needs'),
                  contains('needs a hardware Vulkan device'),
                  contains('"llvmpipe (LLVM 20.1.2, 256 bits)"'),
                  contains('VK_PHYSICAL_DEVICE_TYPE_CPU'),
                  contains('ComputeDevice.cpu'),
                ),
              ),
            ),
          );
          expect(probes, 1);
          expect(client.lastBackend, isNull);
          expect(records, isEmpty);
        } finally {
          service.dispose();
        }
      });
    }

    test('a ComputeDevice.auto GPU hint runs on the CPU with a '
        'warning', () async {
      if (skipWithoutGpu()) return;
      final client = _FakeLiteRtLmRuntimeClient();
      final service = serviceWith(client, softwareOnly);
      try {
        const params = ModelParams(preferredBackend: GpuBackend.vulkan);
        final model = await service.loadModel(modelFile.path, params);
        expect(service.getActiveBackendName(), 'LiteRT-LM cpu');
        await startEngine(service, client, model, params);

        expect(client.lastBackend, 'cpu');
        expect(records, hasLength(1));
        expect(records.single.level, LlamaLogLevel.warn);
        expect(
          records.single.message,
          allOf(
            contains('only software Vulkan devices'),
            contains('"llvmpipe (LLVM 20.1.2, 256 bits)"'),
            contains('ComputeDevice.auto'),
            contains('running on the CPU'),
          ),
        );
      } finally {
        service.dispose();
      }
    });

    for (final (name, adapters) in [
      (
        'a hardware adapter beside llvmpipe',
        const LiteRtLmVulkanAdapters.devices([llvmpipe, discreteGpu]),
      ),
      ('no listed adapter', const LiteRtLmVulkanAdapters.devices([])),
      (
        'an unavailable probe',
        const LiteRtLmVulkanAdapters.unavailable('no loader'),
      ),
    ]) {
      test('ComputeDevice.gpu with $name starts a GPU engine', () async {
        if (skipWithoutGpu()) return;
        final client = _FakeLiteRtLmRuntimeClient();
        final service = serviceWith(client, adapters);
        try {
          const params = ModelParams(device: ComputeDevice.gpu);
          final model = await service.loadModel(modelFile.path, params);
          await startEngine(service, client, model, params);

          expect(probes, 1);
          expect(client.lastBackend, 'gpu');
          expect(records, isEmpty);
        } finally {
          service.dispose();
        }
      });
    }

    group('default probe selection', () {
      var systemProbes = 0;

      setUp(() {
        systemProbes = 0;
        debugLiteRtLmSystemVulkanAdaptersOverride = () {
          systemProbes++;
          return softwareOnly;
        };
      });

      tearDown(() {
        debugLiteRtLmSystemVulkanAdaptersOverride = null;
        debugLiteRtLmAbiOverride = null;
      });

      test('a Linux service with the production client probes the system '
          'loader', () async {
        debugLiteRtLmAbiOverride = Abi.linuxX64;
        final service = LiteRtLmService(useTempCacheDir: false);
        try {
          await expectLater(
            service.loadModel(
              modelFile.path,
              const ModelParams(device: ComputeDevice.gpu),
            ),
            throwsA(isA<LlamaUnsupportedException>()),
          );
          expect(systemProbes, 1);
        } finally {
          service.dispose();
        }
      });

      for (final (name, abi, injected) in [
        ('a macOS service', Abi.macosArm64, null),
        ('a Windows service', Abi.windowsX64, null),
        ('a Linux service with a client factory', Abi.linuxX64, 'legacy'),
        (
          'a Linux service with a runtime client factory',
          Abi.linuxX64,
          'runtime',
        ),
      ]) {
        test('$name does not probe the system loader', () async {
          debugLiteRtLmAbiOverride = abi;
          final service = switch (injected) {
            'legacy' => LiteRtLmService(
              clientFactory: _FakeLiteRtLmRuntimeClient.new,
              useTempCacheDir: false,
            ),
            'runtime' => LiteRtLmService(
              runtimeClientFactory: () =>
                  throw StateError('this test creates no engine'),
              useTempCacheDir: false,
            ),
            _ => LiteRtLmService(useTempCacheDir: false),
          };
          try {
            await service.loadModel(
              modelFile.path,
              const ModelParams(device: ComputeDevice.gpu),
            );
            expect(service.getActiveBackendName(), 'LiteRT-LM gpu');
            expect(systemProbes, 0);
          } finally {
            service.dispose();
          }
        });
      }
    });

    test('a CPU load does not probe the adapters', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = serviceWith(client, softwareOnly);
      try {
        const params = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(modelFile.path, params);
        await startEngine(service, client, model, params);

        expect(probes, 0);
        expect(client.lastBackend, 'cpu');
      } finally {
        service.dispose();
      }
    });
  });

  for (final readOnly in [true, false]) {
    final device = readOnly ? ComputeDevice.cpu : ComputeDevice.gpu;
    test('an unlinked bundle in a directory the process '
        '${readOnly ? 'cannot' : 'can'} write does not retry a failed '
        '${device.name} engine', () async {
      if (device == ComputeDevice.gpu &&
          !liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
        markTestSkipped('No LiteRT-LM GPU backend on this platform.');
        return;
      }
      final File bundle;
      if (readOnly) {
        final readOnlyFile = await readOnlyBundle(caches: true);
        if (readOnlyFile == null) return;
        bundle = readOnlyFile;
      } else {
        final models = await Directory('${tempDir.path}/models').create();
        bundle = File('${models.path}/model.litertlm')
          ..writeAsStringSync('LITERTLM fake model');
        writeLiteRtLmGpuTextCaches(bundle);
      }
      var created = 0;
      final client = _FakeLiteRtLmRuntimeClient(
        initializeError: LiteRtLmEngineCreateError('no engine.'),
      );
      final service = LiteRtLmService(
        clientFactory: () {
          created++;
          return client;
        },
        useTempCacheDir: false,
      );
      try {
        final params = ModelParams(device: device);
        final model = await service.loadModel(bundle.path, params);
        service.createContext(model, params);

        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(
            isA<LlamaException>().having(
              (error) => error.message,
              'message',
              contains('no engine.'),
            ),
          ),
        );
        expect(created, 1);
        expect(
          client.lastCacheDir,
          readOnly
              ? '${suiteTemp().path}/${liteRtLmFallbackCacheDirectoryName()}'
              : isNull,
        );
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');
  }

  for (final modality in ['vision', 'audio']) {
    test(
      'an unlinked bundle in a directory the process cannot write runs a '
      'GPU engine with $modality uncached despite its text GPU caches',
      () async {
        if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
          markTestSkipped('No LiteRT-LM GPU backend on this platform.');
          return;
        }
        final bundle = await readOnlyBundle(caches: true);
        if (bundle == null) return;
        final imageFile = File('${tempDir.path}/image.png');
        await imageFile.writeAsBytes(const [0x89, 0x50, 0x4e, 0x47]);
        var created = 0;
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(
          clientFactory: () {
            created++;
            return client;
          },
          useTempCacheDir: false,
        );
        try {
          const params = ModelParams(device: ComputeDevice.gpu);
          final model = await service.loadModel(bundle.path, params);
          final context = service.createContext(model, params);
          final pending = service.generateChat(context, [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                const LlamaTextContent('Hi'),
                if (modality == 'vision')
                  LlamaImageContent(path: imageFile.path)
                else
                  LlamaAudioContent(bytes: Uint8List.fromList(const [1, 2, 3])),
              ],
            ),
          ], const GenerationParams(maxTokens: 8)).toList();
          await client.generateStarted.future;
          await client.generated.close();
          await pending;

          expect(created, 1);
          expect(client.lastBackend, 'gpu');
          if (modality == 'vision') {
            expect(client.lastVisionBackend, isNotNull);
          } else {
            expect(client.lastAudioBackend, isNotNull);
          }
          expect(client.lastCacheDir, ':nocache');
        } finally {
          service.dispose();
        }
      },
      testOn: '!windows',
    );
  }

  test('an unlinked bundle in a directory the process cannot write does not '
      'retry a failed GPU engine uncached with a configured cache '
      'directory', () async {
    if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
      markTestSkipped('No LiteRT-LM GPU backend on this platform.');
      return;
    }
    final bundle = await readOnlyBundle();
    if (bundle == null) return;
    final configuredDir = '${tempDir.path}/cache';
    var created = 0;
    final client = _FakeLiteRtLmRuntimeClient(
      initializeError: LiteRtLmEngineCreateError('no engine.'),
    );
    final service = LiteRtLmService(
      clientFactory: () {
        created++;
        return client;
      },
      useTempCacheDir: false,
    );
    try {
      final params = ModelParams(
        device: ComputeDevice.gpu,
        liteRtLmCacheDir: configuredDir,
      );
      final model = await service.loadModel(bundle.path, params);
      service.createContext(model, params);

      await expectLater(
        service.tokenize(model, 'hi', true),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('no engine.'),
          ),
        ),
      );
      expect(created, 1);
      expect(client.lastCacheDir, configuredDir);
    } finally {
      service.dispose();
    }
  }, testOn: '!windows');

  test('an unlinked bundle in a directory the process cannot write does not '
      'retry a GPU engine uncached after an error other than engine '
      'creation', () async {
    if (!liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
      markTestSkipped('No LiteRT-LM GPU backend on this platform.');
      return;
    }
    final bundle = await readOnlyBundle(caches: true);
    if (bundle == null) return;
    var created = 0;
    final client = _FakeLiteRtLmRuntimeClient(
      initializeError: StateError('runtime failed'),
    );
    final service = LiteRtLmService(
      clientFactory: () {
        created++;
        return client;
      },
      useTempCacheDir: false,
    );
    try {
      const params = ModelParams(device: ComputeDevice.gpu);
      final model = await service.loadModel(bundle.path, params);
      service.createContext(model, params);

      await expectLater(
        service.tokenize(model, 'hi', true),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'runtime failed',
          ),
        ),
      );
      expect(created, 1);
      expect(client.lastCacheDir, isNull);
    } finally {
      service.dispose();
    }
  }, testOn: '!windows');

  for (final configured in [true, false]) {
    test('an unlinked bundle in a directory the process cannot write keeps '
        '${configured ? 'a configured cache directory' : 'the temp cache '
                  'default'}', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        useTempCacheDir: !configured,
      );
      final models = await Directory('${tempDir.path}/models').create();
      final bundle = File('${models.path}/model.litertlm');
      await bundle.writeAsString('LITERTLM fake model');
      final configuredDir = '${tempDir.path}/cache';
      makeReadOnly(models);
      try {
        final params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          liteRtLmCacheDir: configured ? configuredDir : null,
        );
        final model = await service.loadModel(bundle.path, params);
        await startEngine(service, client, model, params);

        expect(
          client.lastCacheDir,
          configured
              ? configuredDir
              : '${Directory.systemTemp.path}/llamadart_litert_lm',
        );
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');
  }

  test('a failed link keeps the previous model loaded', () async {
    final client = _FakeLiteRtLmRuntimeClient();
    final blocker = File('${tempDir.path}/blocker');
    await blocker.writeAsString('not a directory');
    final service = LiteRtLmService(
      clientFactory: () => client,
      linkParentDirectory: Directory(blocker.path),
    );
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);
    final extensionless = File('${tempDir.path}/download');
    await extensionless.writeAsString('LITERTLM fake model');

    try {
      final model = await service.loadModel(modelFile.path, params);
      await expectLater(
        service.loadModel(extensionless.path, params),
        throwsA(isA<LlamaModelException>()),
      );

      expect(service.getMetadata(model)['general.name'], 'model.litertlm');
      await startEngine(service, client, model, params);
      expect(client.lastModelPath, modelFile.path);
    } finally {
      service.dispose();
    }
  });

  test('a failed link keeps a previous linked model', () async {
    final client = _FakeLiteRtLmRuntimeClient();
    final links = await Directory('${tempDir.path}/links').create();
    var linksCreated = 0;
    final service = LiteRtLmService(
      clientFactory: () => client,
      linkParentDirectory: links,
      createLink: (link, target) {
        if (linksCreated++ > 0) {
          throw FileSystemException('no more links', link.path);
        }
        return link.create(target);
      },
    );
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);
    final first = File('${tempDir.path}/first');
    await first.writeAsString('LITERTLM first');
    final second = File('${tempDir.path}/second');
    await second.writeAsString('LITERTLM second');

    try {
      final model = await service.loadModel(first.path, params);
      await startEngine(service, client, model, params);
      final firstLink = client.lastModelPath!;

      await expectLater(
        service.loadModel(second.path, params),
        throwsA(isA<LlamaUnsupportedException>()),
      );

      expect(service.getMetadata(model)['general.name'], 'first');
      expect(await Link(firstLink).target(), first.absolute.path);
      expect(await File(firstLink).readAsString(), 'LITERTLM first');
      expect(links.listSync(), hasLength(1));
    } finally {
      service.dispose();
    }
  }, testOn: '!windows');

  test(
    'rejects invalid paths and unsupported llama.cpp-specific features',
    () async {
      final service = LiteRtLmService();
      final wrongFormat = File('${tempDir.path}/model.gguf');
      await wrongFormat.writeAsString('fake model');

      try {
        expect(
          () => service.loadModel(
            '/does/not/exist.litertlm',
            const ModelParams(),
          ),
          throwsArgumentError,
        );
        expect(
          () => service.loadModel(wrongFormat.path, const ModelParams()),
          throwsArgumentError,
        );

        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(),
        );

        await expectLater(
          service.generate(
            contextHandle,
            'hello',
            const GenerationParams(grammar: 'root ::= "x"'),
          ),
          emitsError(isA<UnsupportedError>()),
        );
      } finally {
        service.dispose();
      }
    },
  );

  test('rejects media parts before native runtime initialization', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'describe',
          const GenerationParams(),
          parts: const [LlamaImageContent(path: '/tmp/image.png')],
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            contains('media parts'),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'describe',
          const GenerationParams(),
          parts: [LlamaVideoContent(path: '/tmp/clip.mp4')],
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            contains(
              'send them in a chat message with a vision-capable LiteRT-LM bundle',
            ),
          ),
        ),
      );

      expect(fakeClient.initializeStarted.isCompleted, isFalse);
      expect(fakeClient.createConversationCount, 0);
      expect(fakeClient.generateCount, 0);
    } finally {
      service.dispose();
    }
  });

  test(
    'routes native chat media parts through LiteRT-LM message JSON',
    () async {
      final fakeClient = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => fakeClient);
      final imageFile = File('${tempDir.path}/image.png');
      await imageFile.writeAsBytes(const <int>[
        0x89,
        0x50,
        0x4e,
        0x47,
        0x0d,
        0x0a,
        0x1a,
        0x0a,
      ]);

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );

        final chunksFuture = service.generateChat(contextHandle, [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              const LlamaTextContent('Describe this image and audio.'),
              LlamaImageContent(path: imageFile.path),
              LlamaAudioContent(
                bytes: Uint8List.fromList(const <int>[1, 2, 3]),
              ),
            ],
          ),
        ], const GenerationParams(maxTokens: 8)).toList();

        await fakeClient.generateStarted.future;
        fakeClient.generated.add('ok');
        await fakeClient.generated.close();

        expect(await chunksFuture, [utf8.encode('ok')]);
        expect(fakeClient.lastMaxNumImages, 1);
        expect(fakeClient.lastVisionBackend, 'cpu');
        expect(fakeClient.lastAudioBackend, 'cpu');
        expect(fakeClient.lastVisualTokenBudget, 280);
        expect(fakeClient.lastMaxOutputTokens, 8);
        expect(fakeClient.createConversationCount, 1);
        expect(fakeClient.generateCount, 1);

        final message =
            jsonDecode(fakeClient.lastMessageJson!) as Map<String, dynamic>;
        expect(message['role'], 'user');
        expect(message['content'], [
          {'type': 'text', 'text': 'Describe this image and audio.'},
          {'type': 'image', 'path': imageFile.path},
          {
            'type': 'audio',
            'blob': base64Encode(const <int>[1, 2, 3]),
          },
        ]);
      } finally {
        service.dispose();
      }
    },
  );

  group('a turn after an image turn', () {
    late List<_FakeLiteRtLmRuntimeClient> clients;
    late LiteRtLmService service;
    late int modelHandle;
    late int contextHandle;
    late LlamaChatMessage imageTurn;

    setUp(() async {
      clients = [];
      service = LiteRtLmService(
        clientFactory: () {
          final client = _FakeLiteRtLmRuntimeClient();
          clients.add(client);
          return client;
        },
      );
      final imageFile = File('${tempDir.path}/history-image.png');
      await imageFile.writeAsBytes(const <int>[
        0x89,
        0x50,
        0x4e,
        0x47,
        0x0d,
        0x0a,
        0x1a,
        0x0a,
      ]);
      imageTurn = LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [
          const LlamaTextContent('Describe this image.'),
          LlamaImageContent(path: imageFile.path),
        ],
      );
      const params = ModelParams(preferredBackend: GpuBackend.cpu);
      modelHandle = await service.loadModel(modelFile.path, params);
      contextHandle = service.createContext(modelHandle, params);
    });

    tearDown(() => service.dispose());

    Future<void> chat(List<LlamaChatMessage> messages) async {
      int generations() =>
          clients.fold(0, (count, client) => count + client.generateCount);
      final previousGenerations = generations();
      final chunks = service
          .generateChat(
            contextHandle,
            messages,
            const GenerationParams(maxTokens: 8),
          )
          .toList();
      while (generations() == previousGenerations) {
        await Future<void>.delayed(Duration.zero);
      }
      final client = clients.last;
      client.generated.add('ok');
      await client.generated.close();
      expect(await chunks, [utf8.encode('ok')]);
      client.resetGenerated();
    }

    test('keeps the vision engine while the history holds the image', () async {
      await chat([imageTurn]);
      await chat([
        imageTurn,
        LlamaChatMessage.fromText(
          role: LlamaChatRole.assistant,
          text: 'A cat.',
        ),
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Its color?'),
      ]);

      expect(clients, hasLength(1));
      expect(clients.single.lastVisionBackend, 'cpu');
      expect(clients.single.lastMaxNumImages, 1);
      expect(clients.single.generateCount, 2);
    });

    test('a rebuild that names no media keeps the image count', () async {
      await chat([imageTurn]);
      service.cancelGeneration();
      await service.tokenize(modelHandle, 'Hello', false);

      expect(clients, hasLength(2));
      expect(clients.last.lastVisionBackend, 'cpu');
      expect(clients.last.lastMaxNumImages, 1);
    });

    test('drops the image count for a fresh text-only conversation', () async {
      await chat([imageTurn]);
      await chat([
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello'),
      ]);

      expect(clients, hasLength(2));
      expect(clients.first.disposeCount, 1);
      expect(clients.last.lastVisionBackend, isNull);
      expect(clients.last.lastMaxNumImages, isNull);
    });

    test('drops the image count for a fresh audio-only conversation', () async {
      await chat([imageTurn]);
      await chat([
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            LlamaAudioContent(bytes: Uint8List.fromList(const <int>[1, 2, 3])),
            const LlamaTextContent('Transcribe this.'),
          ],
        ),
      ]);

      expect(clients, hasLength(2));
      expect(clients.last.lastVisionBackend, isNull);
      expect(clients.last.lastAudioBackend, 'cpu');
      expect(clients.last.lastMaxNumImages, isNull);
    });
  });

  test(
    'routes encoded image bytes and audio file paths through message JSON',
    () async {
      final fakeClient = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => fakeClient);
      final audioFile = File('${tempDir.path}/audio.wav');
      await audioFile.writeAsBytes(const <int>[
        0x52,
        0x49,
        0x46,
        0x46,
        0x00,
        0x00,
        0x00,
        0x00,
        0x57,
        0x41,
        0x56,
        0x45,
      ]);

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );

        final imageBytes = Uint8List.fromList(const <int>[1, 2, 3, 4]);
        final chunksFuture = service.generateChat(contextHandle, [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              const LlamaTextContent('Describe this image and audio.'),
              LlamaImageContent(bytes: imageBytes),
              LlamaAudioContent(path: audioFile.path),
            ],
          ),
        ], const GenerationParams(maxTokens: 8)).toList();

        await fakeClient.generateStarted.future;
        fakeClient.generated.add('ok');
        await fakeClient.generated.close();

        expect(await chunksFuture, [utf8.encode('ok')]);
        expect(fakeClient.lastMaxNumImages, 1);
        expect(fakeClient.lastVisionBackend, 'cpu');
        expect(fakeClient.lastAudioBackend, 'cpu');
        expect(fakeClient.lastVisualTokenBudget, 280);
        expect(fakeClient.lastMaxOutputTokens, 8);

        final message =
            jsonDecode(fakeClient.lastMessageJson!) as Map<String, dynamic>;
        expect(message['content'], [
          {'type': 'text', 'text': 'Describe this image and audio.'},
          {'type': 'image', 'blob': base64Encode(imageBytes)},
          {'type': 'audio', 'path': audioFile.path},
        ]);
      } finally {
        service.dispose();
      }
    },
  );

  test(
    'retries renamed audio bundles with only the audio executor on CPU',
    () async {
      final gpuAudioClient = _FakeLiteRtLmRuntimeClient(
        initializeError: StateError('GPU audio executor is incompatible'),
      );
      final cpuAudioClient = _FakeLiteRtLmRuntimeClient();
      final recreatedCpuAudioClient = _FakeLiteRtLmRuntimeClient();
      final clients = <_FakeLiteRtLmRuntimeClient>[
        gpuAudioClient,
        cpuAudioClient,
        recreatedCpuAudioClient,
      ];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
      );
      final renamedModelFile = File('${tempDir.path}/renamed-bundle.litertlm');
      await renamedModelFile.writeAsString('fake model');
      final imageFile = File('${tempDir.path}/gpu-media-image.png');
      await imageFile.writeAsBytes(const <int>[
        0x89,
        0x50,
        0x4e,
        0x47,
        0x0d,
        0x0a,
        0x1a,
        0x0a,
      ]);

      if (!service.getAvailableBackendInfo().contains('gpu')) {
        service.dispose();
        return;
      }

      try {
        final modelHandle = await service.loadModel(
          renamedModelFile.path,
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
        );

        final chunksFuture = service.generateChat(contextHandle, [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              const LlamaTextContent('Answer the spoken request.'),
              LlamaImageContent(path: imageFile.path),
              LlamaAudioContent(
                bytes: Uint8List.fromList(const <int>[1, 2, 3]),
              ),
            ],
          ),
        ], const GenerationParams(maxTokens: 8)).toList();

        await cpuAudioClient.generateStarted.future;
        cpuAudioClient.generated.add('ok');
        await cpuAudioClient.generated.close();

        expect(await chunksFuture, [utf8.encode('ok')]);
        expect(gpuAudioClient.lastBackend, 'gpu');
        expect(gpuAudioClient.lastVisionBackend, 'gpu');
        expect(gpuAudioClient.lastAudioBackend, 'gpu');
        expect(gpuAudioClient.disposeCount, 1);
        expect(cpuAudioClient.lastBackend, 'gpu');
        expect(cpuAudioClient.lastVisionBackend, 'gpu');
        expect(cpuAudioClient.lastAudioBackend, 'cpu');

        final recreatedChunksFuture = service.generateChat(contextHandle, [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              const LlamaTextContent('Compare the images and audio.'),
              LlamaImageContent(path: imageFile.path),
              LlamaImageContent(path: imageFile.path),
              LlamaAudioContent(
                bytes: Uint8List.fromList(const <int>[1, 2, 3]),
              ),
            ],
          ),
        ], const GenerationParams(maxTokens: 8)).toList();

        await recreatedCpuAudioClient.generateStarted.future;
        recreatedCpuAudioClient.generated.add('again');
        await recreatedCpuAudioClient.generated.close();

        expect(await recreatedChunksFuture, [utf8.encode('again')]);
        expect(cpuAudioClient.disposeCount, 1);
        expect(recreatedCpuAudioClient.lastBackend, 'gpu');
        expect(recreatedCpuAudioClient.lastVisionBackend, 'gpu');
        expect(recreatedCpuAudioClient.lastAudioBackend, 'cpu');
        expect(recreatedCpuAudioClient.lastMaxNumImages, 2);
        expect(nextClient, 3);
      } finally {
        service.dispose();
      }
    },
  );

  test('forgets learned CPU audio fallback when another model loads', () async {
    final gpuAudioClient = _FakeLiteRtLmRuntimeClient(
      initializeError: StateError('GPU audio executor is incompatible'),
    );
    final cpuAudioClient = _FakeLiteRtLmRuntimeClient();
    final nextModelGpuAudioClient = _FakeLiteRtLmRuntimeClient();
    final clients = <_FakeLiteRtLmRuntimeClient>[
      gpuAudioClient,
      cpuAudioClient,
      nextModelGpuAudioClient,
    ];
    var nextClient = 0;
    final service = LiteRtLmService(clientFactory: () => clients[nextClient++]);
    final nextModelFile = File('${tempDir.path}/next-model.litertlm');
    await nextModelFile.writeAsString('different fake model');

    if (!service.getAvailableBackendInfo().contains('gpu')) {
      service.dispose();
      return;
    }

    try {
      final firstModelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
      );
      final firstContextHandle = service.createContext(
        firstModelHandle,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
      );

      final firstChunksFuture = service.generateChat(firstContextHandle, [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            const LlamaTextContent('Transcribe this.'),
            LlamaAudioContent(bytes: Uint8List.fromList(const <int>[1, 2, 3])),
          ],
        ),
      ], const GenerationParams(maxTokens: 8)).toList();

      await cpuAudioClient.generateStarted.future;
      cpuAudioClient.generated.add('first');
      await cpuAudioClient.generated.close();
      expect(await firstChunksFuture, [utf8.encode('first')]);
      expect(cpuAudioClient.lastAudioBackend, 'cpu');

      final nextModelHandle = await service.loadModel(
        nextModelFile.path,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
      );
      final nextContextHandle = service.createContext(
        nextModelHandle,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
      );
      final nextChunksFuture = service.generateChat(nextContextHandle, [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            const LlamaTextContent('Transcribe this too.'),
            LlamaAudioContent(bytes: Uint8List.fromList(const <int>[4, 5, 6])),
          ],
        ),
      ], const GenerationParams(maxTokens: 8)).toList();

      await nextModelGpuAudioClient.generateStarted.future;
      nextModelGpuAudioClient.generated.add('second');
      await nextModelGpuAudioClient.generated.close();

      expect(await nextChunksFuture, [utf8.encode('second')]);
      expect(nextModelGpuAudioClient.lastAudioBackend, 'gpu');
      expect(nextClient, 3);
    } finally {
      service.dispose();
    }
  });

  test('does not force unrelated same-name bundles to CPU audio', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);
    final sameNameModelFile = File('${tempDir.path}/gemma-4-E2B-it.litertlm');
    await sameNameModelFile.writeAsString('unrelated fake model');

    if (!service.getAvailableBackendInfo().contains('gpu')) {
      service.dispose();
      return;
    }

    try {
      final modelHandle = await service.loadModel(
        sameNameModelFile.path,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
      );

      final chunksFuture = service.generateChat(contextHandle, [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            const LlamaTextContent('Answer the spoken request.'),
            LlamaAudioContent(bytes: Uint8List.fromList(const <int>[1, 2, 3])),
          ],
        ),
      ], const GenerationParams(maxTokens: 8)).toList();

      await fakeClient.generateStarted.future;
      fakeClient.generated.add('ok');
      await fakeClient.generated.close();

      expect(await chunksFuture, [utf8.encode('ok')]);
      expect(fakeClient.lastBackend, 'gpu');
      expect(fakeClient.lastVisionBackend, isNull);
      expect(fakeClient.lastAudioBackend, 'gpu');
    } finally {
      service.dispose();
    }
  });

  test('preserves the primary error when CPU audio fallback fails', () async {
    final primaryError = StateError('primary GPU audio failure');
    final gpuAudioClient = _FakeLiteRtLmRuntimeClient(
      initializeError: primaryError,
    );
    final cpuAudioClient = _FakeLiteRtLmRuntimeClient(
      initializeError: StateError('CPU audio fallback failure'),
    );
    final clients = <_FakeLiteRtLmRuntimeClient>[
      gpuAudioClient,
      cpuAudioClient,
    ];
    var nextClient = 0;
    final service = LiteRtLmService(clientFactory: () => clients[nextClient++]);

    if (!service.getAvailableBackendInfo().contains('gpu')) {
      service.dispose();
      return;
    }

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.gpu),
      );

      await expectLater(
        service.generateChat(contextHandle, [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              const LlamaTextContent('Answer the spoken request.'),
              LlamaAudioContent(
                bytes: Uint8List.fromList(const <int>[1, 2, 3]),
              ),
            ],
          ),
        ], const GenerationParams(maxTokens: 8)).drain<void>(),
        throwsA(same(primaryError)),
      );

      expect(gpuAudioClient.lastAudioBackend, 'gpu');
      expect(gpuAudioClient.disposeCount, 1);
      expect(cpuAudioClient.lastAudioBackend, 'cpu');
      expect(cpuAudioClient.disposeCount, 1);
      expect(nextClient, 2);
    } finally {
      service.dispose();
    }
  });

  test(
    'rejects unsupported native chat media shapes before runtime init',
    () async {
      final fakeClient = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => fakeClient);

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );

        Future<void> expectMediaError(
          List<LlamaContentPart> content,
          Matcher matcher,
        ) {
          return expectLater(
            service.generateChat(contextHandle, [
              LlamaChatMessage.withContent(
                role: LlamaChatRole.user,
                content: content,
              ),
            ], const GenerationParams()),
            emitsError(matcher),
          );
        }

        await expectMediaError(
          const [LlamaImageContent(path: '')],
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'message',
            contains('must not be empty'),
          ),
        );

        await expectMediaError(
          [LlamaImageContent(path: '${tempDir.path}/missing.png')],
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'message',
            contains('image file does not exist'),
          ),
        );

        await expectMediaError(
          [LlamaImageContent(bytes: Uint8List(0))],
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'message',
            contains('must not be empty'),
          ),
        );

        await expectLater(
          service.generateChat(contextHandle, const [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [LlamaImageContent(url: 'https://example.com/a.png')],
            ),
          ], const GenerationParams()),
          emitsError(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('remote image URLs'),
                contains('LlamaImageContent.url'),
              ),
            ),
          ),
        );

        await expectMediaError(
          const [LlamaImageContent()],
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'message',
            contains('image content must provide'),
          ),
        );

        await expectMediaError(
          const [LlamaAudioContent(path: '')],
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'message',
            contains('must not be empty'),
          ),
        );

        await expectMediaError(
          [LlamaAudioContent(path: '${tempDir.path}/missing.wav')],
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'message',
            contains('audio file does not exist'),
          ),
        );

        await expectMediaError(
          [LlamaAudioContent(bytes: Uint8List(0))],
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'message',
            contains('must not be empty'),
          ),
        );

        await expectLater(
          service.generateChat(contextHandle, [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                LlamaImageContent(
                  bytes: Uint8List.fromList(const <int>[0, 0, 0]),
                  width: 1,
                  height: 1,
                ),
              ],
            ),
          ], const GenerationParams()),
          emitsError(
            isA<UnsupportedError>().having(
              (error) => error.message.toString(),
              'message',
              contains('raw RGB image bytes'),
            ),
          ),
        );

        await expectLater(
          service.generateChat(contextHandle, [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                LlamaAudioContent(samples: Float32List.fromList([0.1])),
              ],
            ),
          ], const GenerationParams()),
          emitsError(
            isA<UnsupportedError>().having(
              (error) => error.message.toString(),
              'message',
              contains('raw PCM audio samples'),
            ),
          ),
        );

        await expectMediaError(
          const [LlamaAudioContent()],
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'message',
            contains('audio content must provide'),
          ),
        );

        await expectMediaError(
          [LlamaVideoContent(path: '/tmp/clip.mp4')],
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            contains(
              'send them in a chat message with a vision-capable LiteRT-LM bundle',
            ),
          ),
        );

        expect(fakeClient.initializeStarted.isCompleted, isFalse);
        expect(fakeClient.createConversationCount, 0);
        expect(fakeClient.generateCount, 0);
      } finally {
        service.dispose();
      }
    },
  );

  test(
    'rejects unsupported native chat media message roles and parts',
    () async {
      final fakeClient = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => fakeClient);
      final imageFile = File('${tempDir.path}/image.png');
      await imageFile.writeAsBytes(const <int>[
        0x89,
        0x50,
        0x4e,
        0x47,
        0x0d,
        0x0a,
        0x1a,
        0x0a,
      ]);

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );

        Future<void> expectMediaError(
          List<LlamaChatMessage> messages,
          String expectedMessage,
        ) {
          return expectLater(
            service.generateChat(
              contextHandle,
              messages,
              const GenerationParams(),
            ),
            emitsError(
              isA<UnsupportedError>().having(
                (error) => error.message.toString(),
                'message',
                contains(expectedMessage),
              ),
            ),
          );
        }

        await expectMediaError([
          LlamaChatMessage.withContent(
            role: LlamaChatRole.system,
            content: [LlamaImageContent(path: imageFile.path)],
          ),
          const LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text: 'hello',
          ),
        ], 'system messages');

        await expectMediaError([
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              LlamaImageContent(path: imageFile.path),
              const LlamaThinkingContent('thinking'),
            ],
          ),
        ], 'thinking content');

        await expectMediaError([
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              LlamaImageContent(path: imageFile.path),
              const LlamaToolCallContent(
                name: 'lookup',
                arguments: <String, Object?>{},
                rawJson: '{}',
              ),
            ],
          ),
        ], 'tool-call content');

        await expectMediaError([
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              LlamaImageContent(path: imageFile.path),
              const LlamaToolResultContent(name: 'lookup', result: 'ok'),
            ],
          ),
        ], 'tool-result content');

        expect(fakeClient.initializeStarted.isCompleted, isFalse);
        expect(fakeClient.createConversationCount, 0);
        expect(fakeClient.generateCount, 0);
      } finally {
        service.dispose();
      }
    },
  );

  test(
    'allows text parts already represented in the rendered prompt',
    () async {
      final fakeClient = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => fakeClient);

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );

        final chunksFuture = service
            .generate(
              contextHandle,
              'hello',
              const GenerationParams(),
              parts: const [LlamaTextContent('hello')],
            )
            .toList();

        await fakeClient.generateStarted.future;
        fakeClient.generated.add('ok');
        await fakeClient.generated.close();

        expect(await chunksFuture, [utf8.encode('ok')]);
        expect(fakeClient.createConversationCount, 1);
        expect(fakeClient.generateCount, 1);
      } finally {
        service.dispose();
      }
    },
  );

  test('passes LiteRT-LM tokenization APIs to the client', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient()
      ..tokenizeResult = const <int>[2, 10, 11]
      ..detokenizeResult = 'hello';
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      expect(await service.tokenize(modelHandle, 'hello', true), [2, 10, 11]);
      expect(
        await service.detokenize(modelHandle, const [10, 11], false),
        'hello',
      );
      expect(
        () => service.detokenize(modelHandle, const [10, 11], true),
        throwsUnsupportedError,
      );
      expect(fakeClient.lastModelPath, modelFile.path);
      expect(fakeClient.lastBackend, 'cpu');
      expect(fakeClient.lastMaxTokens, 3072);
      expect(fakeClient.lastMinLogLevel, 3);
      expect(fakeClient.lastTokenizeText, 'hello');
      expect(fakeClient.lastTokenizeAddSpecial, isTrue);
      expect(fakeClient.lastDetokenizeTokens, [10, 11]);
    } finally {
      service.dispose();
    }
  });

  test('recovers after replacement client initialization fails', () async {
    final firstClient = _FakeLiteRtLmRuntimeClient()
      ..tokenizeResult = const <int>[1];
    final failingClient = _FakeLiteRtLmRuntimeClient(
      initializeError: StateError('planned initialization failure'),
    );
    final retryClient = _FakeLiteRtLmRuntimeClient()
      ..tokenizeResult = const <int>[3];
    final clients = [firstClient, failingClient, retryClient];
    var nextClient = 0;
    final service = LiteRtLmService(clientFactory: () => clients[nextClient++]);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      expect(await service.tokenize(modelHandle, 'first', true), [1]);

      await expectLater(
        service
            .generate(
              contextHandle,
              'hello',
              const GenerationParams(maxTokens: 7, speculativeDecoding: true),
            )
            .drain<void>(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('planned initialization failure'),
          ),
        ),
      );

      expect(firstClient.disposeCount, 1);
      expect(failingClient.disposeCount, 1);
      expect(await service.tokenize(modelHandle, 'retry', true), [3]);
      expect(retryClient.lastTokenizeText, 'retry');
      expect(nextClient, 3);
    } finally {
      service.dispose();
    }
  });

  test('maps log levels to LiteRT-LM native log levels', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient()
      ..tokenizeResult = const <int>[1];
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      service.setLogLevel(LlamaLogLevel.none);
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );

      await service.tokenize(modelHandle, 'hello', false);
      expect(fakeClient.lastMinLogLevel, 1000);

      service.setLogLevel(LlamaLogLevel.debug);
      expect(fakeClient.lastSetMinLogLevel, 1);

      service.setLogLevel(LlamaLogLevel.error);
      expect(fakeClient.lastSetMinLogLevel, 4);
    } finally {
      service.dispose();
    }
  });

  test('keeps LiteRT-LM speculative decoding disabled by default', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );

      final done = service
          .generate(
            contextHandle,
            'hello',
            const GenerationParams(maxTokens: 7),
          )
          .drain<void>();

      await fakeClient.generateStarted.future;
      await fakeClient.generated.close();
      await done;
      expect(fakeClient.lastSpeculativeDecoding, isFalse);
    } finally {
      service.dispose();
    }
  });

  test('passes LiteRT-LM MTP config as speculative decoding', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(preferredBackend: GpuBackend.cpu),
      );

      final done = service
          .generate(
            contextHandle,
            'hello',
            const GenerationParams(
              maxTokens: 7,
              speculativeDecodingConfig: SpeculativeDecodingConfig.mtp(),
            ),
          )
          .drain<void>();

      await fakeClient.generateStarted.future;
      await fakeClient.generated.close();
      await done;
      expect(fakeClient.lastSpeculativeDecoding, isTrue);
    } finally {
      service.dispose();
    }
  });

  for (final chat in [false, true]) {
    for (final requestedTopK in [0, 1, 40]) {
      test('uses greedy LiteRT sampling for zero temperature '
          '(chat=$chat, topK=$requestedTopK)', () async {
        final fakeClient = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => fakeClient);
        const modelParams = ModelParams(preferredBackend: GpuBackend.cpu);
        try {
          final model = await service.loadModel(modelFile.path, modelParams);
          final context = service.createContext(model, modelParams);
          final params = GenerationParams(
            temp: 0,
            topK: requestedTopK,
            topP: 0.4,
            seed: 9,
          );
          final stream = chat
              ? service.generateChat(
                  context,
                  const [
                    LlamaChatMessage.fromText(
                      role: LlamaChatRole.user,
                      text: '2+2?',
                    ),
                  ],
                  params,
                  enableThinking: false,
                )
              : service.generate(context, '2+2?', params);
          final chunks = stream.toList();
          await fakeClient.generateStarted.future;
          fakeClient.generated.add('4');
          await fakeClient.generated.close();
          expect(await chunks, [utf8.encode('4')]);
          expect(fakeClient.lastTemperature, 0);
          expect(fakeClient.lastTopK, 1);
          expect(fakeClient.lastTopP, 0.4);
          expect(fakeClient.lastSeed, 9);
        } finally {
          service.dispose();
        }
      });
    }
  }

  group('cancelled image engine recovery', () {
    const generation = GenerationParams(
      maxTokens: 32,
      temp: 0,
      seed: 9,
      speculativeDecoding: false,
    );
    late _FakeLiteRtLmRuntimeClient firstClient;
    late _FakeLiteRtLmRuntimeClient nextClient;
    late LiteRtLmService service;
    late ModelParams params;
    late int context;

    List<LlamaChatMessage> messages({String modality = 'image'}) => [
      LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [
          const LlamaTextContent('describe'),
          if (modality == 'image')
            LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
          if (modality == 'audio')
            LlamaAudioContent(bytes: Uint8List.fromList([4, 5, 6])),
        ],
      ),
    ];

    Stream<List<int>> generate({String modality = 'image'}) =>
        service.generateChat(
          context,
          messages(modality: modality),
          generation,
          enableThinking: false,
        );

    Future<void> finish(
      Stream<List<int>> stream,
      _FakeLiteRtLmRuntimeClient client,
    ) async {
      final done = stream.toList();
      await client.generateStarted.future;
      client.generated.add('answer');
      await client.generated.close();
      expect(await done, [utf8.encode('answer')]);
    }

    setUp(() async {
      firstClient = _FakeLiteRtLmRuntimeClient();
      nextClient = _FakeLiteRtLmRuntimeClient();
      params = ModelParams(
        device: ComputeDevice.cpu,
        contextSize: 768,
        numberOfThreads: 2,
        liteRtLmCacheDir: '${tempDir.path}/recovery-cache',
      );
      service = LiteRtLmService(
        clientFactory: () =>
            firstClient.disposeCount == 0 ? firstClient : nextClient,
        linkParentDirectory: tempDir,
        useTempCacheDir: false,
      );
      final model = await service.loadModel(modelFile.path, params);
      context = service.createContext(model, params);
    });

    tearDown(() => service.dispose());

    for (final explicitCancel in [false, true]) {
      test('recreates a settled cancelled image engine on its next use '
          '(requested: $explicitCancel)', () async {
        final done = generate().drain<void>();
        await firstClient.generateStarted.future;
        if (explicitCancel) service.cancelGeneration();
        firstClient.finishReason = explicitCancel
            ? null
            : LiteRtLmFinishReason.cancelled;
        await firstClient.generated.close();
        await done;
        expect(firstClient.disposeCount, 0);
        expect(nextClient.initializeStarted.isCompleted, isFalse);

        await finish(generate(), nextClient);
        expect(firstClient.disposeCount, 1);
        expect(nextClient.lastModelPath, firstClient.lastModelPath);
        expect(nextClient.lastBackend, 'cpu');
        expect(nextClient.lastVisionBackend, 'cpu');
        expect(nextClient.lastCacheDir, firstClient.lastCacheDir);
        expect(nextClient.lastMaxTokens, 768);
        expect(nextClient.lastMaxNumImages, 1);
        expect(nextClient.lastNumberOfThreads, 2);
        expect(nextClient.lastSpeculativeDecoding, isFalse);
        expect(nextClient.lastTemperature, 0);
        expect(nextClient.lastTopK, 1);
        expect(nextClient.lastSeed, 9);
        expect(service.getContextSize(context), 768);

        nextClient.resetGenerated();
        await finish(generate(), nextClient);
        expect(nextClient.disposeCount, 0);
        expect(nextClient.generateCount, 2);
      });
    }

    for (final modality in ['image', 'text', 'audio']) {
      test('keeps ordinary reuse for $modality '
          '(cancelled: ${modality != 'image'})', () async {
        final done = generate(modality: modality).drain<void>();
        await firstClient.generateStarted.future;
        if (modality != 'image') {
          service.cancelGeneration();
          firstClient.finishReason = LiteRtLmFinishReason.cancelled;
        }
        await firstClient.generated.close();
        await done;
        firstClient
          ..resetGenerated()
          ..finishReason = LiteRtLmFinishReason.stop;
        await finish(generate(modality: modality), firstClient);
        expect(firstClient.disposeCount, 0);
        expect(nextClient.initializeStarted.isCompleted, isFalse);
      });
    }

    test(
      'a late subscription cancellation recreates the settled image engine',
      () async {
        await finish(generate(), firstClient);
        service.cancelGeneration();
        expect(firstClient.disposeCount, 0);
        await finish(generate(), nextClient);
        expect(firstClient.disposeCount, 1);
      },
    );

    test(
      'a refused image cancellation remains visible before recovery',
      () async {
        final done = generate().drain<void>();
        await firstClient.generateStarted.future;
        final refusal = LlamaStateException('Cancellation was refused.');
        firstClient.cancelError = refusal;
        expect(service.cancelGeneration, throwsA(same(refusal)));
        await firstClient.generated.close();
        await done;
        expect(firstClient.disposeCount, 0);
        await finish(generate(), nextClient);
        expect(firstClient.disposeCount, 1);
      },
    );

    test(
      'subscription cancellation retains the engine until final drain',
      () async {
        final drain = Completer<void>();
        firstClient.resetGenerated(
          onCancel: () async {
            await drain.future;
            firstClient
              ..settlement = LiteRtLmNativeSettlement.settled
              ..finishReason = LiteRtLmFinishReason.cancelled;
          },
        );
        final firstChunk = Completer<void>();
        final subscription = generate().listen((_) => firstChunk.complete());
        await firstClient.generateStarted.future;
        firstClient
          ..settlement = LiteRtLmNativeSettlement.pending
          ..generated.add('partial');
        await firstChunk.future;
        service.cancelGeneration();
        final cancelled = subscription.cancel();
        try {
          await Future<void>.delayed(Duration.zero);
          expect(service.nativeSettlement, LiteRtLmNativeSettlement.pending);
          expect(firstClient.disposeCount, 0);
          expect(nextClient.initializeStarted.isCompleted, isFalse);
          expect(service.dispose, throwsA(isA<LlamaStateException>()));
        } finally {
          drain.complete();
          await cancelled;
        }
        expect(service.nativeSettlement, LiteRtLmNativeSettlement.settled);
        expect(firstClient.disposeCount, 0);
        await finish(generate(), nextClient);
        expect(firstClient.disposeCount, 1);
      },
    );

    for (final unsettled in [
      LiteRtLmNativeSettlement.pending,
      LiteRtLmNativeSettlement.quarantined,
    ]) {
      test(
        'recovery never closes an engine whose lifetime is $unsettled',
        () async {
          final done = generate().drain<void>();
          await firstClient.generateStarted.future;
          service.cancelGeneration();
          firstClient.finishReason = LiteRtLmFinishReason.cancelled;
          await firstClient.generated.close();
          await done;
          firstClient.settlement = unsettled;
          try {
            await expectLater(
              generate().drain<void>(),
              throwsA(isA<LlamaStateException>()),
            );
            expect(firstClient.disposeCount, 0);
            expect(nextClient.initializeStarted.isCompleted, isFalse);
          } finally {
            firstClient.settlement = LiteRtLmNativeSettlement.settled;
          }
          await finish(generate(), nextClient);
          expect(firstClient.disposeCount, 1);
        },
      );
    }
  });

  group('finish reasons', () {
    const params = ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu);

    final expectations = <LiteRtLmFinishReason?, BackendGenerationLimit?>{
      LiteRtLmFinishReason.length: BackendGenerationLimit.maxTokens,
      LiteRtLmFinishReason.contextExhausted: BackendGenerationLimit.contextSize,
      LiteRtLmFinishReason.stop: null,
      LiteRtLmFinishReason.unknown: null,
      LiteRtLmFinishReason.cancelled: null,
      LiteRtLmFinishReason.error: null,
      null: null,
    };

    for (final chat in [false, true]) {
      Stream<List<int>> generate(
        LiteRtLmService service,
        int context, {
        List<String> stopSequences = const [],
      }) {
        final generationParams = GenerationParams(
          maxTokens: 4,
          stopSequences: stopSequences,
        );
        return chat
            ? service.generateChat(context, const [
                LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
              ], generationParams)
            : service.generate(context, 'Hi', generationParams);
      }

      final kind = chat ? 'chat' : 'raw';

      for (final MapEntry(key: reason, value: limit) in expectations.entries) {
        test('$kind generation maps $reason to $limit', () async {
          final client = _FakeLiteRtLmRuntimeClient();
          final service = LiteRtLmService(clientFactory: () => client);
          try {
            final model = await service.loadModel(modelFile.path, params);
            final context = service.createContext(model, params);
            final done = generate(service, context).drain<void>();
            await client.generateStarted.future;
            client
              ..generated.add('partial')
              ..finishReason = reason;
            await client.generated.close();
            await done;
            expect(service.lastGenerationLimit, limit);
          } finally {
            service.dispose();
          }
        });
      }

      test('$kind cancellation wins over a reported limit', () async {
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);
          final done = generate(service, context).drain<void>();
          await client.generateStarted.future;
          client
            ..generated.add('partial')
            ..finishReason = LiteRtLmFinishReason.length;
          service.cancelGeneration();
          await client.generated.close();
          await done;
          expect(service.lastGenerationLimit, isNull);
        } finally {
          service.dispose();
        }
      });

      test('$kind stop sequence wins over a reported limit', () async {
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);
          final text = generate(
            service,
            context,
            stopSequences: ['END'],
          ).expand((chunk) => chunk).toList();
          await client.generateStarted.future;
          client
            ..generated.add('done END tail')
            ..finishReason = LiteRtLmFinishReason.length;
          await client.generated.close();
          expect(utf8.decode(await text), 'done ');
          expect(service.lastGenerationLimit, isNull);
        } finally {
          service.dispose();
        }
      });

      test('$kind failed generation clears the previous limit', () async {
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        try {
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);
          final first = generate(service, context).drain<void>();
          await client.generateStarted.future;
          client.finishReason = LiteRtLmFinishReason.length;
          await client.generated.close();
          await first;
          expect(service.lastGenerationLimit, BackendGenerationLimit.maxTokens);

          client.resetGenerated();
          final second = expectLater(
            generate(service, context).drain<void>(),
            throwsA(isA<StateError>()),
          );
          await pumpEventQueue();
          client.generated.addError(StateError('native failure'));
          await client.generated.close();
          await second;
          expect(service.lastGenerationLimit, isNull);
        } finally {
          service.dispose();
        }
      });
    }
  });

  test('passes supported LiteRT-LM generation options to the client', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      final chunks = <List<int>>[];
      final subscription = service
          .generate(
            contextHandle,
            'hello',
            const GenerationParams(
              maxTokens: 7,
              temp: 0.3,
              topK: 5,
              topP: 0.4,
              seed: 123,
              stopSequences: ['STOP'],
              speculativeDecoding: true,
            ),
          )
          .listen(chunks.add);

      await fakeClient.generateStarted.future;
      fakeClient.generated.add('alpha STOP hidden');
      await fakeClient.generated.close();
      await subscription.asFuture<void>();

      expect(fakeClient.lastModelPath, modelFile.path);
      expect(fakeClient.lastBackend, 'cpu');
      expect(fakeClient.lastMaxTokens, 3072);
      expect(fakeClient.lastOutputTokens, 256);
      expect(fakeClient.lastMaxOutputTokens, 7);
      expect(fakeClient.lastTemperature, 0.3);
      expect(fakeClient.lastTopK, 5);
      expect(fakeClient.lastTopP, 0.4);
      expect(fakeClient.lastSeed, 123);
      expect(fakeClient.lastSpeculativeDecoding, isTrue);
      expect(fakeClient.lastNpuBackend, isFalse);
      expect(utf8.decode(chunks.expand((chunk) => chunk).toList()), 'alpha ');
      expect(fakeClient.cancelCount, 1);
    } finally {
      service.dispose();
    }
  });

  group('LiteRT-LM cache directory', () {
    final records = <LlamaLogRecord>[];

    setUp(() {
      records.clear();
      LlamaLogger.instance.setLevel(LlamaLogLevel.warn);
      LlamaLogger.instance.setHandler(records.add);
    });

    tearDown(() {
      LlamaLogger.instance.setLevel(LlamaLogLevel.none);
      LlamaLogger.instance.setHandler(null);
    });

    Future<void> createEngine(
      LiteRtLmService service,
      _FakeLiteRtLmRuntimeClient client,
      ModelParams params, {
      File? file,
    }) async {
      final model = await service.loadModel((file ?? modelFile).path, params);
      final context = service.createContext(model, params);
      final chunks = service
          .generate(context, 'hello', const GenerationParams(maxTokens: 1))
          .toList();
      await client.generateStarted.future;
      await client.generated.close();
      await chunks;
    }

    File writeCache(Directory dir, String name, int bytes) {
      return File('${dir.path}${Platform.pathSeparator}$name')
        ..writeAsBytesSync(List<int>.filled(bytes, 0));
    }

    test('default directory is platform specific', () async {
      expect(Directory.systemTemp.path, suiteTemp().path);
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      try {
        await createEngine(
          service,
          client,
          const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu),
        );
        if (Platform.isMacOS || Platform.isAndroid) {
          expect(
            client.lastCacheDir,
            '${suiteTemp().path}/$liteRtLmTempCacheDirectoryName',
          );
        } else {
          expect(client.lastCacheDir, isNull);
        }
      } finally {
        service.dispose();
      }
    });

    test('the default directory prunes the suite temp directory, never the '
        'real one', () async {
      // Checked first: a load reaching the real directory would delete the
      // program caches apps keep there.
      expect(Directory.systemTemp.path, suiteTemp().path);
      final defaultDir = Directory(
        '${suiteTemp().path}/$liteRtLmTempCacheDirectoryName',
      )..createSync();
      final sentinel = writeCache(
        defaultDir,
        'sentinel.litertlm_1_2_mldrift_program_cache.bin',
        64,
      );
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      try {
        await createEngine(
          service,
          client,
          const ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmMaxProgramCacheBytes: 32,
          ),
        );
        expect(
          sentinel.existsSync(),
          !(Platform.isMacOS || Platform.isAndroid),
        );
      } finally {
        service.dispose();
        defaultDir.deleteSync(recursive: true);
      }
    });

    test('configured directory is created and forwarded', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      final cacheDir = Directory('${tempDir.path}/nested/cache');
      try {
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
          ),
        );
        expect(client.lastCacheDir, cacheDir.path);
        expect(cacheDir.existsSync(), isTrue);
      } finally {
        service.dispose();
      }
    });

    File sparseCache(Directory dir, String name, int bytes) {
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      final raf = file.openSync(mode: FileMode.write);
      try {
        raf.truncateSync(bytes);
      } finally {
        raf.closeSync();
      }
      return file;
    }

    List<String> leaseFiles(Directory dir) => [
      for (final entry in dir.listSync())
        if (entry.uri.pathSegments.last.startsWith(liteRtLmCacheLeasePrefix))
          entry.path,
    ];

    for (final (bytes, kept) in [
      (ModelParams.defaultLiteRtLmMaxProgramCacheBytes, true),
      (ModelParams.defaultLiteRtLmMaxProgramCacheBytes + 1, false),
    ]) {
      test('null cap applies the 1 GiB default to a $bytes byte program '
          'cache', () async {
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        final cacheDir = Directory('${tempDir.path}/cache')..createSync();
        final program = sparseCache(
          cacheDir,
          'm_1_2_mldrift_program_cache.bin',
          bytes,
        );
        try {
          await createEngine(
            service,
            client,
            ModelParams(
              liteRtLmBackend: LiteRtLmBackendPreference.cpu,
              liteRtLmCacheDir: cacheDir.path,
            ),
          );
          expect(ModelParams.defaultLiteRtLmMaxProgramCacheBytes, 1 << 30);
          expect(program.existsSync(), kept);
          if (kept) {
            expect(records, isEmpty);
          } else {
            expect(
              records.single.message,
              contains('liteRtLmMaxProgramCacheBytes=1073741824'),
            );
          }
        } finally {
          service.dispose();
        }
      });
    }

    test('a raised cap keeps a program cache above the default', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      final program = sparseCache(
        cacheDir,
        'm_1_2_mldrift_program_cache.bin',
        ModelParams.defaultLiteRtLmMaxProgramCacheBytes + 1,
      );
      try {
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
            liteRtLmMaxProgramCacheBytes:
                2 * ModelParams.defaultLiteRtLmMaxProgramCacheBytes,
          ),
        );
        expect(program.existsSync(), isTrue);
        expect(records, isEmpty);
      } finally {
        service.dispose();
      }
    });

    test('unlimited cap keeps every program cache and still leases the '
        'directory', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      final program = sparseCache(
        cacheDir,
        'm_1_2_mldrift_program_cache.bin',
        4 * ModelParams.defaultLiteRtLmMaxProgramCacheBytes,
      );
      List<String>? leasesAtInitialize;
      client.onInitialize = () => leasesAtInitialize = leaseFiles(cacheDir);
      try {
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
            liteRtLmMaxProgramCacheBytes:
                ModelParams.unlimitedLiteRtLmProgramCacheBytes,
          ),
        );
        expect(program.existsSync(), isTrue);
        expect(records, isEmpty);
        expect(leasesAtInitialize, hasLength(2));
      } finally {
        service.dispose();
      }
      expect(leaseFiles(cacheDir), isEmpty);
    });

    test('pruning keeps a cache leased under a differently cased model '
        'name until the engine is disposed', () async {
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      final alias = File('${tempDir.path}/MODEL.litertlm');
      if (!alias.existsSync()) {
        modelFile.copySync(alias.path);
      }
      final params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        liteRtLmCacheDir: cacheDir.path,
        liteRtLmMaxProgramCacheBytes: 32,
      );
      final firstClient = _FakeLiteRtLmRuntimeClient();
      final first = LiteRtLmService(clientFactory: () => firstClient);
      final secondClient = _FakeLiteRtLmRuntimeClient();
      final second = LiteRtLmService(clientFactory: () => secondClient);
      final thirdClient = _FakeLiteRtLmRuntimeClient();
      final third = LiteRtLmService(clientFactory: () => thirdClient);
      try {
        await createEngine(first, firstClient, params, file: alias);
        final inUse = writeCache(
          cacheDir,
          'model.litertlm_1_2_mldrift_program_cache.bin',
          64,
        );
        final unused = writeCache(
          cacheDir,
          'other.litertlm_1_2_mldrift_program_cache.bin',
          64,
        );

        await createEngine(second, secondClient, params);
        expect(inUse.existsSync(), isTrue);
        expect(unused.existsSync(), isFalse);

        first.dispose();
        second.dispose();
        await createEngine(third, thirdClient, params);
        expect(inUse.existsSync(), isFalse);
      } finally {
        first.dispose();
        second.dispose();
        third.dispose();
      }
      expect(leaseFiles(cacheDir), isEmpty);
    });

    test('pruning keeps a linked embedding model cache until its engine '
        'is disposed', () async {
      final cacheDir = Directory(p.join(tempDir.path, 'cache'))..createSync();
      final bundle = File(p.join(tempDir.path, 'embedding.bin'))
        ..writeAsStringSync('LITERTLM fake model');
      final embeddingClient = _FakeEmbeddingRuntimeClient();
      final embedding = LiteRtLmService(
        runtimeClientFactory: () => embeddingClient,
        linkParentDirectory: tempDir,
      );
      final chatClient = _FakeLiteRtLmRuntimeClient();
      final chat = LiteRtLmService(clientFactory: () => chatClient);
      const maxBytes = 32;

      try {
        final params = LiteRtLmModelParams(
          embeddingEngine: true,
          device: ComputeDevice.cpu,
          cacheDir: cacheDir.path,
        );
        final model = await embedding.loadModel(bundle.path, params);
        final context = embedding.createContext(model, params);
        await embedding.embed(context, [
          [
            LiteRtLmEmbeddingPart(0, Uint8List.fromList([65])),
          ],
        ], normalize: false);

        final runtimeModelName = p.basename(embeddingClient.modelPath!);
        expect(runtimeModelName, endsWith('.litertlm'));
        final inUse = writeCache(
          cacheDir,
          '${runtimeModelName}_1_2$liteRtLmProgramCacheSuffix',
          64,
        );
        final unused = writeCache(
          cacheDir,
          'other.litertlm_1_2$liteRtLmProgramCacheSuffix',
          64,
        );

        await createEngine(
          chat,
          chatClient,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
            liteRtLmMaxProgramCacheBytes: maxBytes,
          ),
        );
        expect(unused.existsSync(), isFalse);
        expect(inUse.existsSync(), isTrue);

        embedding.dispose();
        pruneLiteRtLmProgramCaches(cacheDir.path, maxBytes);
        expect(inUse.existsSync(), isFalse);
      } finally {
        embedding.dispose();
        chat.dispose();
      }
    });

    for (final suffix in ['/', '//']) {
      test('pruning deletes the program caches of the model being loaded in '
          "a cache directory ending in '$suffix'", () async {
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        final cacheDir = Directory('${tempDir.path}/cache')..createSync();
        final own = writeCache(
          cacheDir,
          'model.litertlm_1_2_mldrift_program_cache.bin',
          64,
        );
        try {
          await createEngine(
            service,
            client,
            ModelParams(
              liteRtLmBackend: LiteRtLmBackendPreference.cpu,
              liteRtLmCacheDir: '${cacheDir.path}$suffix',
              liteRtLmMaxProgramCacheBytes: 32,
            ),
          );
          expect(own.existsSync(), isFalse);
        } finally {
          service.dispose();
        }
        expect(leaseFiles(cacheDir), isEmpty);
      });
    }

    test(
      'failed native cleanup retains its lease until cleanup succeeds',
      () async {
        final client = _FakeLiteRtLmRuntimeClient()
          ..disposeError = StateError('dispose failed');
        final service = LiteRtLmService(clientFactory: () => client);
        final cacheDir = Directory('${tempDir.path}/cache')..createSync();
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
          ),
        );
        expect(leaseFiles(cacheDir), hasLength(2));

        expect(service.dispose, throwsStateError);
        expect(leaseFiles(cacheDir), hasLength(2));
        client.disposeError = null;
        service.dispose();
        expect(leaseFiles(cacheDir), isEmpty);
      },
    );

    test(
      'pending callbacks retain the client and lease until native settlement',
      () async {
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);
        final cacheDir = Directory('${tempDir.path}/cache')..createSync();
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
          ),
        );
        client.settlement = LiteRtLmNativeSettlement.pending;
        expect(service.dispose, throwsA(isA<LlamaStateException>()));
        expect(client.disposeCount, 0);
        expect(leaseFiles(cacheDir), hasLength(2));
        client.settlement = LiteRtLmNativeSettlement.settled;
        service.dispose();
        expect(client.disposeCount, 1);
        expect(leaseFiles(cacheDir), isEmpty);
      },
    );

    test(
      'failed cleanup preserves the model link and protects caches from pruning',
      () async {
        final client = _FakeLiteRtLmRuntimeClient();
        final links = Directory('${tempDir.path}/links')..createSync();
        final service = LiteRtLmService(
          clientFactory: () => client,
          linkParentDirectory: links,
        );
        final original = File('${tempDir.path}/download')
          ..writeAsStringSync('LITERTLM fake model');
        final cacheDir = Directory('${tempDir.path}/cache')..createSync();
        final params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          liteRtLmCacheDir: cacheDir.path,
        );
        final model = await service.loadModel(original.path, params);
        await startEngine(service, client, model, params);
        final runtimePath = client.lastModelPath!;
        final runtimeName = File(runtimePath).uri.pathSegments.last;
        final program = writeCache(
          cacheDir,
          '${runtimeName}_1_2_mldrift_program_cache.bin',
          16,
        );
        client.disposeError = StateError('native cleanup failed');
        expect(service.dispose, throwsStateError);
        expect(Link(runtimePath).existsSync(), isTrue);
        expect(leaseFiles(cacheDir), hasLength(2));
        pruneLiteRtLmProgramCaches(cacheDir.path, 0);
        expect(program.existsSync(), isTrue);
        client.disposeError = null;
        service.dispose();
        expect(links.listSync(), isEmpty);
        expect(leaseFiles(cacheDir), isEmpty);
        pruneLiteRtLmProgramCaches(cacheDir.path, 0);
        expect(program.existsSync(), isFalse);
        expect(original.existsSync(), isTrue);
      },
      testOn: '!windows',
    );

    test('a failed engine create releases its lease', () async {
      final client = _FakeLiteRtLmRuntimeClient(
        initializeError: LiteRtLmEngineCreateError('no engine.'),
      );
      final service = LiteRtLmService(clientFactory: () => client);
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      try {
        final params = ModelParams(
          device: ComputeDevice.cpu,
          liteRtLmCacheDir: cacheDir.path,
        );
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);
        await expectLater(
          service.tokenize(model, 'hi', true),
          throwsA(isA<LlamaModelException>()),
        );
        expect(leaseFiles(cacheDir), isEmpty);
      } finally {
        service.dispose();
      }
    });

    test('bundle-side caches are neither pruned nor leased without a cache '
        'directory', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        useTempCacheDir: false,
      );
      final program = writeCache(
        tempDir,
        'model.litertlm_1_2_mldrift_program_cache.bin',
        64,
      );
      try {
        await createEngine(
          service,
          client,
          const ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmMaxProgramCacheBytes: 0,
          ),
        );
        expect(client.lastCacheDir, isNull);
        expect(program.existsSync(), isTrue);
        expect(leaseFiles(tempDir), isEmpty);
        expect(records, isEmpty);
      } finally {
        service.dispose();
      }
    });

    test('caches next to a linked bundle are neither pruned nor leased '
        'without a cache directory', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        linkParentDirectory: await Directory('${tempDir.path}/links').create(),
        useTempCacheDir: false,
      );
      final models = await Directory('${tempDir.path}/models').create();
      final extensionless = File('${models.path}/download');
      await extensionless.writeAsString('LITERTLM fake model');
      final program = writeCache(
        models,
        'download_1_2_mldrift_program_cache.bin',
        64,
      );
      const params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        liteRtLmMaxProgramCacheBytes: 0,
      );
      try {
        final model = await service.loadModel(extensionless.path, params);
        await startEngine(service, client, model, params);
        expect(client.lastCacheDir, models.absolute.path);
        expect(program.existsSync(), isTrue);
        expect(leaseFiles(models), isEmpty);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('a linked bundle leases its caches under the name the runtime '
        'loads it by', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(
        clientFactory: () => client,
        linkParentDirectory: await Directory('${tempDir.path}/links').create(),
      );
      final models = await Directory('${tempDir.path}/models').create();
      final extensionless = File('${models.path}/download');
      await extensionless.writeAsString('LITERTLM fake model');
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      List<String>? leasedModels;
      client.onInitialize = () => leasedModels = [
        for (final lease in leaseFiles(cacheDir))
          if (!lease.endsWith('.lock')) File(lease).readAsStringSync(),
      ];
      final params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        liteRtLmCacheDir: cacheDir.path,
      );
      try {
        final model = await service.loadModel(extensionless.path, params);
        await startEngine(service, client, model, params);
        final runtimeName = File(client.lastModelPath!).uri.pathSegments.last;
        expect(runtimeName, isNot('download'));
        expect(leasedModels, [runtimeName]);
      } finally {
        service.dispose();
      }
    }, testOn: '!windows');

    test('a :nocache cache directory is forwarded without creating, pruning '
        'or leasing a directory', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      // Listed rather than checked by path: `:nocache` is not a valid path on
      // Windows.
      Set<String> workingDirectoryNames() => {
        for (final entry in Directory.current.listSync())
          entry.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty),
      };
      final before = workingDirectoryNames();
      if (!Platform.isWindows && !before.contains(liteRtLmNoCacheDirectory)) {
        addTearDown(() {
          final created = Directory(liteRtLmNoCacheDirectory);
          if (created.existsSync()) created.deleteSync(recursive: true);
        });
      }
      try {
        await createEngine(
          service,
          client,
          const ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: liteRtLmNoCacheDirectory,
            liteRtLmMaxProgramCacheBytes: 0,
          ),
        );
        expect(client.lastCacheDir, liteRtLmNoCacheDirectory);
        expect(workingDirectoryNames().difference(before), isEmpty);
        expect(records.map((record) => record.level), [LlamaLogLevel.warn]);
      } finally {
        service.dispose();
      }
    });

    test('a :nocache cache directory never prunes or leases a directory of '
        'that name', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      final relative = Directory(liteRtLmNoCacheDirectory);
      if (relative.existsSync()) {
        markTestSkipped('${relative.absolute.path} already exists.');
        return;
      }
      relative.createSync();
      final program = writeCache(
        relative,
        'model.litertlm_1_2_mldrift_program_cache.bin',
        64,
      );
      List<String>? leasesAtInitialize;
      client.onInitialize = () => leasesAtInitialize = leaseFiles(relative);
      try {
        await createEngine(
          service,
          client,
          const ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: liteRtLmNoCacheDirectory,
            liteRtLmMaxProgramCacheBytes: 0,
          ),
        );
        expect(program.existsSync(), isTrue);
        expect(leasesAtInitialize, isEmpty);
      } finally {
        service.dispose();
        relative.deleteSync(recursive: true);
      }
    }, testOn: '!windows');

    test('cap deletes an oversized program cache before engine create and '
        'logs one warning', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      final program = writeCache(
        cacheDir,
        'm_1_2_mldrift_program_cache.bin',
        64,
      );
      final small = writeCache(cacheDir, 'n_1_2_mldrift_program_cache.bin', 8);
      final weights = writeCache(
        cacheDir,
        'm_1_2_mldrift_weight_cache.bin',
        64,
      );
      final xnnpack = writeCache(cacheDir, 'm.litertlm.xnnpack_cache', 64);
      bool? programExistedAtInitialize;
      client.onInitialize = () {
        programExistedAtInitialize = program.existsSync();
      };
      try {
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
            liteRtLmMaxProgramCacheBytes: 32,
          ),
        );
        expect(programExistedAtInitialize, isFalse);
        expect(small.existsSync(), isTrue);
        expect(weights.existsSync(), isTrue);
        expect(xnnpack.existsSync(), isTrue);
        expect(records, hasLength(1));
        expect(records.single.level, LlamaLogLevel.warn);
        expect(
          records.single.message,
          allOf(
            contains(program.path),
            contains('64 bytes'),
            contains('issues/552'),
          ),
        );
      } finally {
        service.dispose();
      }
    });

    test('warning is suppressed above the Dart warn log level', () async {
      LlamaLogger.instance.setLevel(LlamaLogLevel.error);
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client)
        ..setLogLevel(LlamaLogLevel.warn);
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      final program = writeCache(
        cacheDir,
        'm_1_2_mldrift_program_cache.bin',
        64,
      );
      try {
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
            liteRtLmMaxProgramCacheBytes: 32,
          ),
        );
        expect(program.existsSync(), isFalse);
        expect(records, isEmpty);
      } finally {
        service.dispose();
      }
    });

    test('native log level does not gate the warning', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client)
        ..setLogLevel(LlamaLogLevel.none);
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      final program = writeCache(
        cacheDir,
        'm_1_2_mldrift_program_cache.bin',
        64,
      );
      try {
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
            liteRtLmMaxProgramCacheBytes: 32,
          ),
        );
        expect(program.existsSync(), isFalse);
        expect(records, hasLength(1));
        expect(records.single.level, LlamaLogLevel.warn);
      } finally {
        service.dispose();
      }
    });

    test('a failed delete does not fail engine create', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      final cacheDir = Directory('${tempDir.path}/cache')..createSync();
      final program = writeCache(
        cacheDir,
        'm_1_2_mldrift_program_cache.bin',
        64,
      );
      Process.runSync('chmod', ['a-w', cacheDir.path]);
      try {
        await createEngine(
          service,
          client,
          ModelParams(
            liteRtLmBackend: LiteRtLmBackendPreference.cpu,
            liteRtLmCacheDir: cacheDir.path,
            liteRtLmMaxProgramCacheBytes: 32,
          ),
        );
        expect(client.lastCacheDir, cacheDir.path);
        expect(records, hasLength(1));
        if (program.existsSync()) {
          expect(records.single.error, isA<FileSystemException>());
        }
      } finally {
        Process.runSync('chmod', ['u+w', cacheDir.path]);
        service.dispose();
      }
    }, testOn: '!windows');

    group('creation lock', () {
      Future<List<List<int>>> beginCreate(
        LiteRtLmService service,
        ModelParams params, {
        File? model,
      }) async {
        final handle = await service.loadModel(
          (model ?? modelFile).path,
          params,
        );
        final context = service.createContext(handle, params);
        return service
            .generate(context, 'hello', const GenerationParams(maxTokens: 1))
            .toList();
      }

      Future<void> finishCreate(
        _FakeLiteRtLmRuntimeClient client,
        Future<List<List<int>>> chunks,
      ) async {
        await client.generateStarted.future;
        await client.generated.close();
        await chunks;
      }

      Directory newCacheDir([String name = 'cache']) =>
          Directory('${tempDir.path}/$name')..createSync();

      List<String> creationLockFiles(Directory dir) => [
        for (final entry in dir.listSync(recursive: true))
          if (entry.uri.pathSegments.last.startsWith(
            liteRtLmCacheCreationLockPrefix,
          ))
            entry.path,
      ];

      ModelParams cpuParams(Directory? cacheDir) => ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        liteRtLmCacheDir: cacheDir?.path,
      );

      const settle = Duration(milliseconds: 300);
      const patience = Duration(seconds: 10);

      test('a second engine does not start creating while another creates '
          'the same model in the same cache directory', () async {
        final cacheDir = newCacheDir();
        final params = cpuParams(cacheDir);
        final first = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
        final second = _FakeLiteRtLmRuntimeClient();
        final firstService = LiteRtLmService(clientFactory: () => first);
        final secondService = LiteRtLmService(clientFactory: () => second);
        addTearDown(first.completeInitialize);

        final firstChunks = beginCreate(firstService, params);
        await first.initializeStarted.future;
        final secondChunks = beginCreate(secondService, params);
        await Future<void>.delayed(settle);
        expect(second.initializeStarted.isCompleted, isFalse);

        first.completeInitialize();
        await finishCreate(first, firstChunks);
        await finishCreate(second, secondChunks);
        expect(first.lastCacheDir, cacheDir.path);
        expect(second.lastCacheDir, cacheDir.path);
        firstService.dispose();
        secondService.dispose();
      });

      test('a second engine does not start creating while another creates '
          'the same model under a differently cased name', () async {
        final cacheDir = newCacheDir();
        final params = cpuParams(cacheDir);
        // The same file where the file system ignores case, a copy elsewhere.
        final alias = File('${tempDir.path}/MODEL.litertlm');
        if (!alias.existsSync()) {
          modelFile.copySync(alias.path);
        }
        final first = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
        final second = _FakeLiteRtLmRuntimeClient();
        final firstService = LiteRtLmService(clientFactory: () => first);
        final secondService = LiteRtLmService(clientFactory: () => second);
        addTearDown(first.completeInitialize);

        final firstChunks = beginCreate(firstService, params);
        await first.initializeStarted.future;
        final secondChunks = beginCreate(secondService, params, model: alias);
        await Future<void>.delayed(settle);
        expect(second.initializeStarted.isCompleted, isFalse);
        expect(creationLockFiles(cacheDir), hasLength(1));

        first.completeInitialize();
        await finishCreate(first, firstChunks);
        await finishCreate(second, secondChunks);
        firstService.dispose();
        secondService.dispose();
      });

      test(
        'waits for a lock held under the documented path, then creates',
        () async {
          final cacheDir = newCacheDir();
          final holder = await _holdCreationLock(
            liteRtLmCacheCreationLockPath(cacheDir.path, 'model.litertlm'),
          );
          final client = _FakeLiteRtLmRuntimeClient();
          final service = LiteRtLmService(clientFactory: () => client);

          final chunks = beginCreate(service, cpuParams(cacheDir));
          await Future<void>.delayed(settle);
          expect(client.initializeStarted.isCompleted, isFalse);

          await holder.release();
          await client.initializeStarted.future.timeout(patience);
          await finishCreate(client, chunks);
          service.dispose();
        },
      );

      for (final differs in ['model name', 'cache directory']) {
        test('creating a different $differs does not wait', () async {
          final cacheDir = newCacheDir();
          final otherDir = newCacheDir('other');
          final otherModel = File('${tempDir.path}/other.litertlm')
            ..writeAsStringSync('fake model');
          final first = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
          final second = _FakeLiteRtLmRuntimeClient();
          final firstService = LiteRtLmService(clientFactory: () => first);
          final secondService = LiteRtLmService(clientFactory: () => second);
          addTearDown(first.completeInitialize);

          final firstChunks = beginCreate(firstService, cpuParams(cacheDir));
          await first.initializeStarted.future;
          final secondChunks = beginCreate(
            secondService,
            cpuParams(differs == 'cache directory' ? otherDir : cacheDir),
            model: differs == 'model name' ? otherModel : null,
          );
          await second.initializeStarted.future.timeout(patience);

          first.completeInitialize();
          await finishCreate(first, firstChunks);
          await finishCreate(second, secondChunks);
          firstService.dispose();
          secondService.dispose();
        });
      }

      test('a failed create releases the lock', () async {
        final cacheDir = newCacheDir();
        final params = cpuParams(cacheDir);
        final failing = _FakeLiteRtLmRuntimeClient(
          blockInitialize: true,
          initializeError: StateError('native create failed'),
        );
        final next = _FakeLiteRtLmRuntimeClient();
        final failingService = LiteRtLmService(clientFactory: () => failing);
        final nextService = LiteRtLmService(clientFactory: () => next);
        addTearDown(failing.completeInitialize);

        final failure = expectLater(
          beginCreate(failingService, params),
          throwsA(anything),
        );
        await failing.initializeStarted.future;
        final nextChunks = beginCreate(nextService, params);
        await Future<void>.delayed(settle);
        expect(next.initializeStarted.isCompleted, isFalse);

        failing.completeInitialize();
        await failure;
        await next.initializeStarted.future.timeout(patience);
        await finishCreate(next, nextChunks);
        failingService.dispose();
        nextService.dispose();
      });

      test('without a cache directory the lock sits next to the model and '
          'serializes creation', () async {
        final first = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
        final second = _FakeLiteRtLmRuntimeClient();
        final firstService = LiteRtLmService(
          clientFactory: () => first,
          useTempCacheDir: false,
        );
        final secondService = LiteRtLmService(
          clientFactory: () => second,
          useTempCacheDir: false,
        );
        addTearDown(first.completeInitialize);

        final firstChunks = beginCreate(firstService, cpuParams(null));
        await first.initializeStarted.future;
        expect(first.lastCacheDir, isNull);
        expect(
          File(
            liteRtLmCacheCreationLockPath(tempDir.path, 'model.litertlm'),
          ).existsSync(),
          isTrue,
        );
        final secondChunks = beginCreate(secondService, cpuParams(null));
        await Future<void>.delayed(settle);
        expect(second.initializeStarted.isCompleted, isFalse);

        first.completeInitialize();
        await finishCreate(first, firstChunks);
        await finishCreate(second, secondChunks);
        firstService.dispose();
        secondService.dispose();
      });

      test('a disabled cache takes no lock and waits for nobody', () async {
        final first = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
        final second = _FakeLiteRtLmRuntimeClient();
        final firstService = LiteRtLmService(clientFactory: () => first);
        final secondService = LiteRtLmService(clientFactory: () => second);
        final params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.cpu,
          liteRtLmCacheDir: liteRtLmNoCacheDirectory,
        );
        addTearDown(first.completeInitialize);

        final firstChunks = beginCreate(firstService, params);
        await first.initializeStarted.future;
        final secondChunks = beginCreate(secondService, params);
        await second.initializeStarted.future.timeout(patience);
        expect(creationLockFiles(tempDir), isEmpty);

        first.completeInitialize();
        await finishCreate(first, firstChunks);
        await finishCreate(second, secondChunks);
        firstService.dispose();
        secondService.dispose();
      });

      test('cancelling a waiting create aborts the wait and leaves nothing '
          'behind', () async {
        final cacheDir = newCacheDir();
        final params = cpuParams(cacheDir);
        final holder = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
        final waiter = _FakeLiteRtLmRuntimeClient();
        final holderService = LiteRtLmService(clientFactory: () => holder);
        final waiterService = LiteRtLmService(clientFactory: () => waiter);
        addTearDown(holder.completeInitialize);

        final holderChunks = beginCreate(holderService, params);
        await holder.initializeStarted.future;
        final cancelled = expectLater(
          beginCreate(waiterService, params),
          throwsA(isA<LlamaInferenceException>()),
        );
        await Future<void>.delayed(settle);
        expect(
          waiterService.nativeSettlement,
          LiteRtLmNativeSettlement.pending,
        );
        expect(waiterService.dispose, throwsA(isA<LlamaStateException>()));
        waiterService.cancelGeneration();
        await cancelled.timeout(const Duration(seconds: 1));
        expect(waiter.initializeStarted.isCompleted, isFalse);
        expect(
          waiterService.nativeSettlement,
          LiteRtLmNativeSettlement.settled,
        );
        expect(leaseFiles(cacheDir), hasLength(2));

        holder.completeInitialize();
        await finishCreate(holder, holderChunks);
        final retried = beginCreate(waiterService, params);
        await finishCreate(waiter, retried);
        holderService.dispose();
        waiterService.dispose();
        expect(leaseFiles(cacheDir), isEmpty);
      });

      for (final embedding in [false, true]) {
        final engine = embedding ? 'embedding' : 'conversation';
        test('a cancelled $engine waiter releases a successful retry and '
            'lets the worker dispose', () async {
          final cacheDir = newCacheDir();
          final lockPath = liteRtLmCacheCreationLockPath(
            cacheDir.path,
            'model.litertlm',
          );
          final holder = await _holdCreationLock(lockPath);
          final queued = Completer<void>();
          final acquired = Completer<ModelCacheEntryLock>();
          final conversation = _FakeLiteRtLmRuntimeClient(
            blockInitialize: true,
          );
          final embedder = _FakeEmbeddingRuntimeClient(block: true);
          addTearDown(conversation.dispose);
          final service = LiteRtLmService(
            runtimeClientFactory: () => embedding
                ? embedder
                : LiteRtLmLegacyServiceClient(conversation),
            cacheCreationLocker: (path, {required throwIfCancelled}) {
              expect(path, lockPath);
              throwIfCancelled();
              queued.complete();
              return acquired.future;
            },
          );
          final params = LiteRtLmModelParams(
            device: ComputeDevice.cpu,
            cacheDir: cacheDir.path,
            embeddingEngine: embedding,
          );
          final model = await service.loadModel(modelFile.path, params);
          final context = service.createContext(model, params);
          final handshake = ReceivePort();
          final responses = ReceivePort();
          final cancelled = ReceivePort();
          final disposed = ReceivePort();
          for (final port in [handshake, responses, cancelled, disposed]) {
            addTearDown(port.close);
          }
          runLiteRtLmWorkerForTesting(
            handshake.sendPort,
            service,
            exitOnDispose: false,
            disposeTimeout: const Duration(seconds: 1),
          );
          final worker = await handshake.first.timeout(patience) as SendPort;
          worker.send(
            embedding
                ? LiteRtLmEmbedRequest(
                    context,
                    [
                      [
                        LiteRtLmEmbeddingPart(0, Uint8List.fromList([65])),
                      ],
                    ],
                    false,
                    responses.sendPort,
                  )
                : LiteRtLmGenerateRequest(
                    context,
                    'hello',
                    const GenerationParams(maxTokens: 1),
                    responses.sendPort,
                  ),
          );
          try {
            await queued.future.timeout(patience);
            worker.send(
              embedding
                  ? LiteRtLmCancelEmbeddingRequest(
                      responses.sendPort,
                      cancelled.sendPort,
                    )
                  : LiteRtLmCancelGenerationRequest(cancelled.sendPort),
            );
            expect(
              await cancelled.first.timeout(patience),
              isA<LiteRtLmDoneResponse>().having(
                (response) => response.nativeSettlement,
                'nativeSettlement',
                LiteRtLmNativeSettlement.pending,
              ),
            );

            // A successful retry returns without calling throwIfCancelled.
            await holder.release();
            final retry = _RecordingLock(await _holdCreationLock(lockPath));
            acquired.complete(retry);
            worker.send(LiteRtLmDisposeRequest(disposed.sendPort));
            final result = await disposed
                .firstWhere(
                  (response) => response is! LiteRtLmNativeTeardownStarted,
                )
                .timeout(patience);
            expect(
              result,
              isA<LiteRtLmDoneResponse>(),
              reason: result is LiteRtLmErrorResponse ? result.message : null,
            );
            expect(
              await responses.first.timeout(patience),
              isA<LiteRtLmErrorResponse>()
                  .having((response) => response.kind, 'kind', 'llamaInference')
                  .having(
                    (response) => response.nativeSettlement,
                    'nativeSettlement',
                    LiteRtLmNativeSettlement.settled,
                  ),
            );
            expect(conversation.initializeStarted.isCompleted, isFalse);
            expect(embedder.createStarted.isCompleted, isFalse);
            expect(retry.released, isTrue);
            expect(service.nativeSettlement, LiteRtLmNativeSettlement.settled);
            expect(leaseFiles(cacheDir), isEmpty);
          } finally {
            conversation.completeInitialize();
            embedder.finish();
          }
        });
      }

      for (final cacheEnabled in [false, true]) {
        final scenario = cacheEnabled ? 'an unlockable cache' : ':nocache';
        test(
          'tokenizer creation with $scenario immediately refuses disposal',
          () async {
            final client = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
            final service = LiteRtLmService(
              clientFactory: () => client,
              cacheCreationLocker: (path, {required throwIfCancelled}) async =>
                  null,
            );
            final params = ModelParams(
              liteRtLmBackend: LiteRtLmBackendPreference.cpu,
              liteRtLmCacheDir: cacheEnabled
                  ? newCacheDir().path
                  : liteRtLmNoCacheDirectory,
            );
            final model = await service.loadModel(modelFile.path, params);
            service.createContext(model, params);
            final tokenized = service.tokenize(model, 'one', false);
            final settlement = service.nativeSettlement;
            var refused = false;
            try {
              service.dispose();
            } on LlamaStateException {
              refused = true;
            }
            client.completeInitialize();
            await tokenized.timeout(patience);
            service.dispose();

            expect(settlement, LiteRtLmNativeSettlement.pending);
            expect(refused, isTrue);
          },
        );
      }

      test('an unsettled create keeps the lock', () async {
        final locks = <_RecordingLock>[];
        final unsettled = _FakeLiteRtLmRuntimeClient(
          initializeError: StateError('native create failed'),
        )..settlement = LiteRtLmNativeSettlement.pending;
        final next = _FakeLiteRtLmRuntimeClient();
        final unsettledService = LiteRtLmService(
          clientFactory: () => unsettled,
          useTempCacheDir: false,
          cacheCreationLocker: (path, {required throwIfCancelled}) async {
            final lock = await acquireModelCacheEntryLock(
              path,
              throwIfCancelled: throwIfCancelled,
            );
            if (lock == null) return null;
            final recorded = _RecordingLock(lock);
            locks.add(recorded);
            return recorded;
          },
        );
        final nextService = LiteRtLmService(
          clientFactory: () => next,
          useTempCacheDir: false,
        );
        addTearDown(() async {
          for (final lock in locks) {
            await lock.release();
          }
        });

        await expectLater(
          beginCreate(unsettledService, cpuParams(null)),
          throwsA(anything),
        );
        expect(
          unsettledService.nativeSettlement,
          LiteRtLmNativeSettlement.quarantined,
        );
        expect(locks.single.released, isFalse);
        expect(unsettledService.dispose, throwsA(isA<LlamaStateException>()));
        expect(locks.single.released, isFalse);
        final nextChunks = beginCreate(nextService, cpuParams(null));
        await Future<void>.delayed(settle);
        expect(next.initializeStarted.isCompleted, isFalse);

        await locks.single.release();
        await next.initializeStarted.future.timeout(patience);
        await finishCreate(next, nextChunks);
        nextService.dispose();
      });

      test('a file system that refuses locks creates without one and logs '
          'at debug', () async {
        LlamaLogger.instance.setLevel(LlamaLogLevel.debug);
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(
          clientFactory: () => client,
          cacheCreationLocker: (path, {required throwIfCancelled}) async =>
              null,
        );

        await finishCreate(
          client,
          beginCreate(service, cpuParams(newCacheDir())),
        );
        final unlocked = records.where(
          (record) =>
              record.level == LlamaLogLevel.debug &&
              record.message.contains('Could not lock LiteRT-LM cache'),
        );
        expect(unlocked, hasLength(1));
        service.dispose();
      });

      test('the waiting engine logs once at info', () async {
        LlamaLogger.instance.setLevel(LlamaLogLevel.info);
        final cacheDir = newCacheDir();
        final holder = await _holdCreationLock(
          liteRtLmCacheCreationLockPath(cacheDir.path, 'model.litertlm'),
        );
        final client = _FakeLiteRtLmRuntimeClient();
        final service = LiteRtLmService(clientFactory: () => client);

        final chunks = beginCreate(service, cpuParams(cacheDir));
        await Future<void>.delayed(settle);
        await holder.release();
        await finishCreate(client, chunks);
        final waiting = records.where(
          (record) =>
              record.level == LlamaLogLevel.info &&
              record.message.contains('Waiting for another LiteRT-LM engine'),
        );
        expect(waiting, hasLength(1));
        expect(waiting.single.message, contains(cacheDir.path));
        service.dispose();
      });

      group('embedding engine', () {
        Future<List<List<double>>> beginEmbed(
          LiteRtLmService service,
          Directory cacheDir,
        ) async {
          final loadParams = LiteRtLmModelParams(
            embeddingEngine: true,
            device: ComputeDevice.cpu,
            cacheDir: cacheDir.path,
          );
          final handle = await service.loadModel(modelFile.path, loadParams);
          final context = service.createContext(handle, loadParams);
          return service.embed(context, [
            [
              LiteRtLmEmbeddingPart(0, Uint8List.fromList([65])),
            ],
          ], normalize: false);
        }

        test('creates one at a time per model and cache directory', () async {
          final cacheDir = newCacheDir();
          final first = _FakeEmbeddingRuntimeClient(block: true);
          final second = _FakeEmbeddingRuntimeClient();
          final firstService = LiteRtLmService(
            runtimeClientFactory: () => first,
          );
          final secondService = LiteRtLmService(
            runtimeClientFactory: () => second,
          );
          addTearDown(first.finish);

          final firstEmbedding = beginEmbed(firstService, cacheDir);
          await first.createStarted.future;
          final secondEmbedding = beginEmbed(secondService, cacheDir);
          await Future<void>.delayed(settle);
          expect(second.createStarted.isCompleted, isFalse);

          first.finish();
          expect(await firstEmbedding, [
            [1.0],
          ]);
          await second.createStarted.future.timeout(patience);
          expect(await secondEmbedding, [
            [1.0],
          ]);
          expect(first.cacheDir, cacheDir.path);
          firstService.dispose();
          secondService.dispose();
        });
      });
    });
  });

  group('Android NPU dispatch at engine initialization', () {
    const resolvedDir = '/private/extracted/lib/arm64';
    const explicitDir = '/private/custom/dispatch';
    const apk = '/private/base.apk!/lib/arm64-v8a';
    const tensor = 'libLiteRtDispatch_GoogleTensor.so';
    const qualcomm = 'libLiteRtDispatch_Qualcomm.so';
    late _FakeLiteRtLmRuntimeClient client;
    late List<bool> inspections;
    late List<String> scannedDirectories;

    _FakeLiteRtLmRuntimeClient createClient() =>
        _FakeLiteRtLmRuntimeClient()
          ..npuPlacement = const api.LiteRtLmNpuPlacementReport(
            compatibility: api.LiteRtLmNpuCompatibility.compatible,
            engine: api.LiteRtLmNpuEnginePlacement.admitted,
          );

    setUp(() {
      client = createClient();
      inspections = [];
      scannedDirectories = [];
    });

    LiteRtLmService service({
      List<String> entries = const [tensor],
      String libraryPath = '$resolvedDir/libLiteRtLm.so',
      bool forceAndroidAbi = true,
      _FakeLiteRtLmRuntimeClient Function()? clientFactory,
    }) {
      if (forceAndroidAbi) {
        debugLiteRtLmAbiOverride = Abi.androidArm64;
        addTearDown(() => debugLiteRtLmAbiOverride = null);
      }
      final service = LiteRtLmService(
        clientFactory: clientFactory ?? () => client,
        npuDispatchResolver: LiteRtLmNpuDispatchResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
          inspectLoadedRuntime: ({required bool resolvePath}) {
            inspections.add(resolvePath);
            return (
              dliFname: resolvePath ? libraryPath : null,
              procMaps: null,
              abiError: null,
              libraryLoaded: true,
              hasResolvedSettingsAbi: null,
            );
          },
          directoryExists: (_) => true,
          canReadFile: (_) => true,
          listDirectoryFileNames: (directory) {
            scannedDirectories.add(directory);
            return entries;
          },
        ),
      );
      addTearDown(service.dispose);
      return service;
    }

    for (final directory in [null, explicitDir]) {
      test(
        'forwards the selected directory (override: ${directory != null})',
        () async {
          final runtime = service();
          final params = LiteRtLmModelParams(
            device: ComputeDevice.npu,
            dispatchLibDir: directory,
          );
          final model = await runtime.loadModel(modelFile.path, params);
          runtime.createContext(model, params);
          await runtime.tokenize(model, 'hi', true);
          expect(inspections, [directory == null]);
          expect(scannedDirectories, [directory ?? resolvedDir]);
          expect(client.lastDispatchLibDir, directory ?? resolvedDir);
        },
      );
    }

    test('resolves dispatch once for each context and model load', () async {
      final forwarded = <String?>[];
      final runtime = service(
        clientFactory: () {
          final next = createClient();
          next.onInitialize = () => forwarded.add(next.lastDispatchLibDir);
          return next;
        },
      );
      const automatic = LiteRtLmModelParams(device: ComputeDevice.npu);
      const explicit = LiteRtLmModelParams(
        device: ComputeDevice.npu,
        dispatchLibDir: explicitDir,
      );

      Future<void> initializeContext(
        int model,
        LiteRtLmModelParams params,
      ) async {
        runtime.createContext(model, params);
        await runtime.tokenize(model, 'hi', true);
      }

      final model = await runtime.loadModel(modelFile.path, automatic);
      await initializeContext(model, automatic);
      await initializeContext(model, automatic);
      await initializeContext(model, explicit);
      await initializeContext(model, explicit);
      final reloaded = await runtime.loadModel(modelFile.path, explicit);
      await initializeContext(reloaded, explicit);

      expect(inspections, [true, true, false, false, false]);
      expect(scannedDirectories, [
        resolvedDir,
        resolvedDir,
        explicitDir,
        explicitDir,
        explicitDir,
      ]);
      expect(forwarded, [
        resolvedDir,
        resolvedDir,
        explicitDir,
        explicitDir,
        explicitDir,
      ]);
    });

    const explicitNpu = LiteRtLmModelParams(
      device: ComputeDevice.npu,
      dispatchLibDir: explicitDir,
    );

    for (final (description, updatedEntries, diagnostic, compatibility) in [
      (
        'a second dispatcher is added',
        [tensor, qualcomm],
        'found multiple vendor dispatch libraries',
        api.LiteRtLmNpuCompatibility.incompatible,
      ),
      (
        'the dispatcher is removed',
        <String>[],
        'found no vendor dispatch library',
        api.LiteRtLmNpuCompatibility.unavailable,
      ),
    ]) {
      test('recreation refuses when $description', () async {
        final entries = [tensor];
        final clients = <_FakeLiteRtLmRuntimeClient>[];
        final runtime = service(
          entries: entries,
          clientFactory: () {
            final next = createClient();
            clients.add(next);
            return next;
          },
        );
        final model = await runtime.loadModel(modelFile.path, explicitNpu);
        runtime.createContext(model, explicitNpu);
        await runtime.tokenize(model, 'hi', true);

        entries
          ..clear()
          ..addAll(updatedEntries);
        final context = runtime.createContext(model, explicitNpu);
        await expectLater(
          runtime.tokenize(model, 'hi', true),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains(diagnostic),
            ),
          ),
        );
        expect(scannedDirectories, [explicitDir, explicitDir]);
        expect(clients, hasLength(1));
        final placement = runtime.getLoadReport(context)!.liteRtLmNpuPlacement!;
        expect(placement.compatibility, compatibility);
        expect(placement.engine, api.LiteRtLmNpuEnginePlacement.unknown);
      });
    }

    test('rechecks dispatch on retry after failed recreation', () async {
      final entries = [tensor];
      var attempts = 0;
      final runtime = service(
        entries: entries,
        clientFactory: () {
          final next = createClient();
          if (++attempts == 2) {
            next.onInitialize = () => throw StateError('failed recreation');
          }
          return next;
        },
      );
      final model = await runtime.loadModel(modelFile.path, explicitNpu);
      runtime.createContext(model, explicitNpu);
      await runtime.tokenize(model, 'hi', true);

      runtime.createContext(model, explicitNpu);
      await expectLater(runtime.tokenize(model, 'hi', true), throwsStateError);
      expect(scannedDirectories, [explicitDir, explicitDir]);

      entries.clear();
      await expectLater(
        runtime.tokenize(model, 'hi', true),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('found no vendor dispatch library'),
          ),
        ),
      );
      expect(scannedDirectories, [explicitDir, explicitDir, explicitDir]);
      expect(attempts, 2);
    });

    for (final (
          description,
          override,
          libraryPath,
          entries,
          diagnostic,
          compatibility,
        )
        in [
          (
            'APK-backed runtime',
            null,
            '$apk/libLiteRtLm.so',
            [tensor],
            'useLegacyPackaging = true',
            api.LiteRtLmNpuCompatibility.unavailable,
          ),
          (
            'APK-backed override',
            apk,
            '$resolvedDir/libLiteRtLm.so',
            [tensor],
            'useLegacyPackaging = true',
            api.LiteRtLmNpuCompatibility.unavailable,
          ),
          (
            'no dispatcher',
            null,
            '$resolvedDir/libLiteRtLm.so',
            <String>[],
            'no vendor dispatch library',
            api.LiteRtLmNpuCompatibility.unavailable,
          ),
          (
            'multiple extracted dispatchers',
            null,
            '$resolvedDir/libLiteRtLm.so',
            [qualcomm, tensor],
            '$tensor, $qualcomm',
            api.LiteRtLmNpuCompatibility.incompatible,
          ),
          (
            'multiple explicit dispatchers',
            explicitDir,
            '$resolvedDir/libLiteRtLm.so',
            [qualcomm, tensor],
            '$tensor, $qualcomm',
            api.LiteRtLmNpuCompatibility.incompatible,
          ),
        ]) {
      test('refuses $description before initialization', () async {
        final runtime = service(entries: entries, libraryPath: libraryPath);
        final params = LiteRtLmModelParams(
          device: ComputeDevice.npu,
          dispatchLibDir: override,
        );
        final model = await runtime.loadModel(modelFile.path, params);
        final context = runtime.createContext(model, params);
        await expectLater(
          runtime.tokenize(model, 'hi', true),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(contains(diagnostic), isNot(contains('/private'))),
            ),
          ),
        );
        expect(client.initializeStarted.isCompleted, isFalse);
        final placement = runtime.getLoadReport(context)!.liteRtLmNpuPlacement!;
        expect(placement.compatibility, compatibility);
        expect(placement.engine, api.LiteRtLmNpuEnginePlacement.unknown);
        expect(placement.turn, api.LiteRtLmNpuTurnPlacement.none);
      });
    }

    for (final device in [
      ComputeDevice.auto,
      ComputeDevice.cpu,
      ComputeDevice.gpu,
    ]) {
      test(
        'does not inspect or scan dispatch libraries for ${device.name}',
        () async {
          if (device == ComputeDevice.gpu &&
              !liteRtLmNativeGpuSupportedOnCurrentPlatform()) {
            return;
          }
          final runtime = service(forceAndroidAbi: false);
          final params = LiteRtLmModelParams(device: device);
          final model = await runtime.loadModel(modelFile.path, params);
          runtime.createContext(model, params);
          await runtime.tokenize(model, 'hi', true);
          expect(client.initializeStarted.isCompleted, isTrue);
          expect(inspections, isEmpty);
          expect(scannedDirectories, isEmpty);
          expect(client.lastDispatchLibDir, isNull);
        },
      );
    }
  });

  group('Google Tensor NPU attempt lifetime', () {
    const testedBuild = 'CP1A.260505.005';
    const admitted = api.LiteRtLmNpuPlacementReport(
      compatibility: api.LiteRtLmNpuCompatibility.compatible,
      engine: api.LiteRtLmNpuEnginePlacement.admitted,
    );
    late Directory appData;
    late Directory dispatcher;
    late LiteRtLmTensorNpuGuard guard;
    late _FakeLiteRtLmRuntimeClient client;

    Iterable<File> markers() {
      final noBackup = Directory(p.join(appData.path, 'no_backup'));
      return noBackup.existsSync()
          ? noBackup
                .listSync(recursive: true)
                .whereType<File>()
                .where((file) => file.path.endsWith('.pending'))
          : const <File>[];
    }

    String? properties(String name) => {
      'ro.build.version.sdk': '36',
      'ro.build.id': testedBuild,
      'ro.build.fingerprint': 'google/tensor/fixture',
      'ro.soc.model': 'Tensor fixture',
    }[name];

    setUp(() {
      // The resolver accepts only POSIX-absolute paths; on Windows the fixture
      // stays on the working drive so the drive-less path still resolves.
      appData = (Platform.isWindows ? Directory.current : Directory.systemTemp)
          .createTempSync('tensor_attempt_app_');
      addTearDown(() => appData.deleteSync(recursive: true));
      dispatcher = Directory(p.join(appData.path, 'lib'))..createSync();
      File(
        p.join(dispatcher.path, liteRtLmGoogleTensorDispatcher),
      ).writeAsStringSync('Tensor dispatcher fixture');
      guard = LiteRtLmTensorNpuGuard(
        readProperty: properties,
        appData: () => appData.path,
      );
      debugLiteRtLmAbiOverride = Abi.androidArm64;
      addTearDown(() => debugLiteRtLmAbiOverride = null);
    });

    LiteRtLmService service({
      Object? error,
      bool blockInitialize = true,
      String sdk = '36',
      String buildId = testedBuild,
      String dispatcherName = liteRtLmGoogleTensorDispatcher,
    }) {
      client = _FakeLiteRtLmRuntimeClient(
        blockInitialize: blockInitialize,
        initializeError: error,
      )..npuPlacement = admitted;
      final runtime = LiteRtLmService(
        clientFactory: () => client,
        tensorNpuGuard: guard,
        npuDispatchResolver: LiteRtLmNpuDispatchResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
          inspectLoadedRuntime: ({required bool resolvePath}) => (
            dliFname: p.posix.joinAll([
              '/',
              ...p.split(dispatcher.path).skip(1),
              'libLiteRtLm.so',
            ]),
            procMaps: null,
            abiError: null,
            libraryLoaded: true,
            hasResolvedSettingsAbi: null,
          ),
          listDirectoryFileNames: (_) => [dispatcherName],
          canReadFile: (_) => true,
          readAndroidProperty: (name) => switch (name) {
            'ro.build.version.sdk' => sdk,
            'ro.build.id' => buildId,
            _ => properties(name),
          },
        ),
      );
      addTearDown(runtime.dispose);
      return runtime;
    }

    const params = LiteRtLmModelParams(device: ComputeDevice.npu);

    for (final detokenize in [false, true]) {
      test(
        '${detokenize ? 'detokenize' : 'tokenize'} arms before native creation and clears after admission',
        () async {
          final runtime = service();
          final model = await runtime.loadModel(modelFile.path, params);
          runtime.createContext(model, params);
          final request = detokenize
              ? runtime.detokenize(model, [1], false)
              : runtime.tokenize(model, 'hello', true);
          await client.initializeStarted.future;
          expect(markers(), hasLength(1));
          expect(runtime.nativeSettlement, LiteRtLmNativeSettlement.pending);
          client.completeInitialize();
          await request;
          expect(markers(), isEmpty);
        },
      );
    }

    test('clears the attempt when the library fails to load', () async {
      final error = LlamaBackendInitializationException('library load failed');
      final runtime = service(error: error);
      final model = await runtime.loadModel(modelFile.path, params);
      runtime.createContext(model, params);
      final failure = expectLater(
        runtime.tokenize(model, 'hello', true),
        throwsA(same(error)),
      );

      await client.initializeStarted.future;
      expect(markers(), hasLength(1));
      client.completeInitialize();
      await failure;
      expect(markers(), isEmpty);
    });

    test('arms only after the creation lock is held', () async {
      final cacheDir = Directory(p.join(appData.path, 'files'))..createSync();
      final lock = await _holdCreationLock(
        liteRtLmCacheCreationLockPath(cacheDir.path, 'model.litertlm'),
      );
      final runtime = service();
      final tensorParams = LiteRtLmModelParams(
        device: ComputeDevice.npu,
        cacheDir: cacheDir.path,
      );
      final model = await runtime.loadModel(modelFile.path, tensorParams);
      runtime.createContext(model, tensorParams);
      final request = runtime.tokenize(model, 'hello', true);
      Iterable<File> pending() => appData
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.pending'));

      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(client.initializeStarted.isCompleted, isFalse);
      expect(pending(), isEmpty);
      expect(runtime.nativeSettlement, LiteRtLmNativeSettlement.pending);

      await lock.release();
      await client.initializeStarted.future;
      expect(pending(), hasLength(1));
      client.completeInitialize();
      await request;
      expect(pending(), isEmpty);
    });

    test(
      'holds the marker until cancelled creation settles and emits nothing',
      () async {
        final runtime = service();
        final model = await runtime.loadModel(modelFile.path, params);
        final context = runtime.createContext(model, params);
        final output = runtime
            .generate(context, 'hello', const GenerationParams())
            .toList();
        await client.initializeStarted.future;
        runtime.cancelGeneration();
        expect(markers(), hasLength(1));
        expect(runtime.nativeSettlement, LiteRtLmNativeSettlement.pending);
        client.completeInitialize();
        expect(await output, isEmpty);
        expect(client.generateCount, 0);
        expect(markers(), isEmpty);
      },
    );

    test(
      'keeps the existing typed native placement refusal and clears the marker',
      () async {
        final runtime = service(
          error: LlamaUnsupportedException(
            'LiteRT-LM NPU placement: incompatible, libedgetpu_litert.so not found',
          ),
        );
        client.npuPlacement = const api.LiteRtLmNpuPlacementReport(
          compatibility: api.LiteRtLmNpuCompatibility.incompatible,
        );
        final model = await runtime.loadModel(modelFile.path, params);
        final context = runtime.createContext(model, params);
        final refusal = expectLater(
          runtime.tokenize(model, 'hello', true),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('libedgetpu_litert.so not found'),
            ),
          ),
        );
        await client.initializeStarted.future;
        expect(markers(), hasLength(1));
        client.completeInitialize();
        await refusal;
        expect(markers(), isEmpty);
        expect(
          runtime.getLoadReport(context)!.liteRtLmNpuPlacement!.compatibility,
          api.LiteRtLmNpuCompatibility.incompatible,
        );
      },
    );

    for (final (label, loadParams, backendOverride, expectedSelector) in [
      (
        'LiteRtLmBackendPreference.npu',
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.npu),
        null,
        'LiteRtLmBackendPreference.npu',
      ),
      (
        'backendOverride npu',
        const ModelParams(),
        'npu',
        'preferredBackend: npu',
      ),
    ]) {
      test(
        'deprecated $label engine creation failure throws LlamaUnsupportedException and clears the marker',
        () async {
          final runtime = service(
            error: LiteRtLmEngineCreateError('delegate init failed.'),
          );
          final model = await runtime.loadModel(
            modelFile.path,
            loadParams,
            backendOverride: backendOverride,
          );
          runtime.createContext(model, loadParams);
          final refusal = expectLater(
            runtime.tokenize(model, 'hello', true),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                allOf(
                  contains(expectedSelector),
                  contains('npu engine'),
                  contains('ComputeDevice.cpu'),
                ),
              ),
            ),
          );
          await client.initializeStarted.future;
          expect(markers(), hasLength(1));
          client.completeInitialize();
          await refusal;
          expect(markers(), isEmpty);
        },
      );
    }

    for (final (description, error, clearsMarker) in [
      (
        'clears the marker after a native settings failure',
        LiteRtLmEngineSettingsException('set_max_num_tokens failed.'),
        true,
      ),
      (
        'keeps the marker after an unclassified model failure',
        LlamaModelException('Engine initialization failed.'),
        false,
      ),
      (
        'keeps the marker after an unclassified engine failure',
        LlamaStateException('Engine initialization failed.'),
        false,
      ),
    ]) {
      test(description, () async {
        final runtime = service(error: error);
        final model = await runtime.loadModel(modelFile.path, params);
        runtime.createContext(model, params);
        final failure = expectLater(
          runtime.tokenize(model, 'hello', true),
          throwsA(same(error)),
        );
        await client.initializeStarted.future;
        final marker = markers().single.path;
        client.completeInitialize();
        await failure;
        expect(markers().map((file) => file.path), [if (!clearsMarker) marker]);
      });
    }

    for (final (sdk, buildId, reason) in [
      ('35', 'BP1A.250505.005', 'API 35'),
      ('36', 'BP2A.250605.031', 'BP2A'),
    ]) {
      test('refuses Tensor firmware $sdk/$buildId before arming', () async {
        final runtime = service(
          sdk: sdk,
          buildId: buildId,
          blockInitialize: false,
        );
        final model = await runtime.loadModel(modelFile.path, params);
        runtime.createContext(model, params);
        await expectLater(
          runtime.tokenize(model, 'hello', true),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains(reason),
            ),
          ),
        );
        expect(client.initializeStarted.isCompleted, isFalse);
        expect(markers(), isEmpty);
      });
    }

    test('does not arm for a Qualcomm dispatcher on API 35', () async {
      final runtime = service(
        sdk: '35',
        dispatcherName: 'libLiteRtDispatch_Qualcomm.so',
      );
      final model = await runtime.loadModel(modelFile.path, params);
      runtime.createContext(model, params);
      final request = runtime.tokenize(model, 'hello', true);
      await client.initializeStarted.future;
      expect(markers(), isEmpty);
      client.completeInitialize();
      await request;
      expect(markers(), isEmpty);
    });

    for (final retry in [false, true]) {
      test('unfinished Tensor attempt with retry override $retry', () async {
        final runtime = service(blockInitialize: false);
        final previous = await guard.arm(
          dispatchLibDir: dispatcher.path,
          modelPath: modelFile.path,
          cacheDir: null,
          retry: false,
        );
        await previous.finish(clear: false);
        final settings = params.copyWith(retryUnfinishedNpuAttempt: retry);
        final model = await runtime.loadModel(modelFile.path, settings);
        runtime.createContext(model, settings);
        final request = runtime.detokenize(model, [1], false);
        if (retry) {
          await request;
          expect(client.initializeStarted.isCompleted, isTrue);
          expect(markers(), isEmpty);
        } else {
          await expectLater(
            request,
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                allOf(
                  contains('previous LiteRT-LM Google Tensor NPU attempt'),
                  contains('retryUnfinishedNpuAttempt: true'),
                  contains(markers().single.uri.pathSegments.last),
                  isNot(contains(appData.path)),
                ),
              ),
            ),
          );
          expect(client.initializeStarted.isCompleted, isFalse);
          expect(markers(), hasLength(1));
        }
      });
    }
  });

  test(
    'forced NPU rejects an engine that accepts NPU without evidence',
    () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = _NpuLoadReportService(() => client);
      addTearDown(service.dispose);
      const params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.npu,
        numberOfThreads: 4,
      );
      final model = await service.loadModel(modelFile.path, params);
      final context = service.createContext(model, params);
      final provisional = service.getLoadReport(context)!;
      expect(provisional.isProvisional, isTrue);
      expect(
        provisional.adjustments.single.message,
        contains('for initialization'),
      );
      await expectLater(
        service.tokenize(model, 'hi', true),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(service.getLoadReport(context)!.isProvisional, isTrue);
    },
  );

  test(
    'forced NPU rejects a CPU engine returned after initialization',
    () async {
      final client = _FakeLiteRtLmRuntimeClient()
        ..npuPlacement = const api.LiteRtLmNpuPlacementReport(
          compatibility: api.LiteRtLmNpuCompatibility.compatible,
          engine: api.LiteRtLmNpuEnginePlacement.resolvedElsewhere,
        );
      final service = _NpuLoadReportService(() => client);
      addTearDown(service.dispose);
      const params = ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.npu,
      );
      final model = await service.loadModel(modelFile.path, params);
      final context = service.createContext(model, params);
      await expectLater(
        service.tokenize(model, 'hi', true),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('resolvedElsewhere'),
          ),
        ),
      );
      expect(client.lastBackend, 'npu');
      expect(
        service.getLoadReport(context)!.liteRtLmNpuPlacement!.engine,
        api.LiteRtLmNpuEnginePlacement.resolvedElsewhere,
      );
    },
  );

  for (final chat in [false, true]) {
    for (final exit in [
      'conversation setup cancellation',
      'zero-token request',
    ]) {
      test('pre-send $exit clears NPU placement (chat: $chat)', () async {
        const admitted = api.LiteRtLmNpuPlacementReport(
          compatibility: api.LiteRtLmNpuCompatibility.compatible,
          engine: api.LiteRtLmNpuEnginePlacement.admitted,
        );
        final client = _FakeLiteRtLmRuntimeClient()..npuPlacement = admitted;
        final service = _NpuLoadReportService(() => client);
        addTearDown(service.dispose);
        const params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.npu,
        );
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        Stream<List<int>> generate(String prompt, GenerationParams params) =>
            chat
            ? service.generateChat(context, [
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: prompt,
                ),
              ], params)
            : service.generate(context, prompt, params);
        final first = generate('first', const GenerationParams()).toList();
        await client.generateStarted.future;
        client.npuPlacement = const api.LiteRtLmNpuPlacementReport(
          compatibility: api.LiteRtLmNpuCompatibility.compatible,
          engine: api.LiteRtLmNpuEnginePlacement.admitted,
          turn: api.LiteRtLmNpuTurnPlacement.participated,
          turnId: 1,
        );
        client.generated.add('answer');
        await client.generated.close();
        expect(await first, isNotEmpty);

        if (exit == 'conversation setup cancellation') {
          client.onCreateConversation = service.cancelGeneration;
        }
        final next = exit == 'zero-token request'
            ? const GenerationParams(maxTokens: 0)
            : const GenerationParams();
        final handshake = ReceivePort();
        final responses = ReceivePort();
        final disposed = ReceivePort();
        for (final port in [handshake, responses, disposed]) {
          addTearDown(port.close);
        }
        runLiteRtLmWorkerForTesting(
          handshake.sendPort,
          service,
          exitOnDispose: false,
        );
        final worker = await handshake.first as SendPort;
        try {
          worker.send(
            chat
                ? LiteRtLmGenerateChatRequest(
                    context,
                    const [
                      LlamaChatMessage.fromText(
                        role: LlamaChatRole.user,
                        text: 'second',
                      ),
                    ],
                    next,
                    responses.sendPort,
                  )
                : LiteRtLmGenerateRequest(
                    context,
                    'second',
                    next,
                    responses.sendPort,
                  ),
          );
          final response = await responses.first;
          expect(response, isA<LiteRtLmDoneResponse>());
          final snapshot = (response as LiteRtLmDoneResponse).npuPlacement!;
          expect(snapshot.compatibility, admitted.compatibility);
          expect(snapshot.engine, admitted.engine);
          expect(snapshot.turn, api.LiteRtLmNpuTurnPlacement.none);
          expect(snapshot.turnId, isNull);
          expect(
            service.getLoadReport(context)!.liteRtLmNpuPlacement!.turn,
            api.LiteRtLmNpuTurnPlacement.none,
          );
        } finally {
          worker.send(LiteRtLmDisposeRequest(disposed.sendPort));
          await disposed.firstWhere(
            (response) => response is LiteRtLmDoneResponse,
          );
        }
        expect(client.generateCount, 1);
      });
    }
  }

  for (final (participates, chat) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test(
      'service requires NPU turn evidence (participates: $participates, chat: $chat)',
      () async {
        final client = _FakeLiteRtLmRuntimeClient()
          ..npuPlacement = const api.LiteRtLmNpuPlacementReport(
            compatibility: api.LiteRtLmNpuCompatibility.compatible,
            engine: api.LiteRtLmNpuEnginePlacement.admitted,
          );
        final service = _NpuLoadReportService(() => client);
        addTearDown(service.dispose);
        const params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.npu,
        );
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        final chunks = <String>[];
        const generation = GenerationParams();
        final stream = chat
            ? service.generateChat(context, const [
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: 'hello',
                ),
              ], generation)
            : service.generate(context, 'hello', generation);
        final completion = stream.forEach(
          (bytes) => chunks.add(utf8.decode(bytes)),
        );
        final result = expectLater(
          completion,
          participates ? completes : throwsA(isA<LlamaUnsupportedException>()),
        );
        await client.generateStarted.future;
        expect(service.getLoadReport(context)!.isProvisional, isFalse);
        expect(service.getLoadReport(context)!.adjustments, isEmpty);
        client.generated.add('answer');
        await Future<void>.delayed(Duration.zero);
        expect(chunks, isEmpty);
        final turn = participates
            ? api.LiteRtLmNpuTurnPlacement.participated
            : api.LiteRtLmNpuTurnPlacement.cpuFallback;
        client.npuPlacement = api.LiteRtLmNpuPlacementReport(
          compatibility: api.LiteRtLmNpuCompatibility.compatible,
          engine: api.LiteRtLmNpuEnginePlacement.admitted,
          turn: turn,
        );
        await client.generated.close();
        await result;
        expect(chunks, participates ? ['answer'] : isEmpty);
        expect(
          service.getLoadReport(context)!.liteRtLmNpuPlacement!.turn,
          turn,
        );
      },
    );
  }

  for (final chat in [false, true]) {
    test(
      'NPU service flushes its own hold after progress (chat: $chat)',
      () async {
        var participating = false;
        final client = _FakeLiteRtLmRuntimeClient()
          ..npuPlacement = const api.LiteRtLmNpuPlacementReport(
            compatibility: api.LiteRtLmNpuCompatibility.compatible,
            engine: api.LiteRtLmNpuEnginePlacement.admitted,
            turn: api.LiteRtLmNpuTurnPlacement.pending,
          )
          ..wrapGeneratedStream = (stream) =>
              LiteRtLmNpuTurnProgressStream(stream, () => participating);
        final service = _NpuLoadReportService(() => client);
        addTearDown(service.dispose);
        const params = ModelParams(
          liteRtLmBackend: LiteRtLmBackendPreference.npu,
        );
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        final stream = chat
            ? service.generateChat(context, const [
                LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hi'),
              ], const GenerationParams())
            : service.generate(context, 'hi', const GenerationParams());
        final chunks = <String>[];
        final done = expectLater(
          stream.forEach((bytes) => chunks.add(utf8.decode(bytes))),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await client.generateStarted.future;
        try {
          client.generated.add('held');
          await Future<void>.delayed(Duration.zero);
          client.generated.add('also held');
          await Future<void>.delayed(Duration.zero);
          expect(chunks, isEmpty);
          participating = true;
          client.generated.add('released');
          await Future<void>.delayed(Duration.zero);
          expect(chunks, ['held', 'also held', 'released']);
          client.generated.add('live');
          await Future<void>.delayed(Duration.zero);
          expect(chunks, ['held', 'also held', 'released', 'live']);
        } finally {
          client.npuPlacement = const api.LiteRtLmNpuPlacementReport(
            compatibility: api.LiteRtLmNpuCompatibility.compatible,
            engine: api.LiteRtLmNpuEnginePlacement.admitted,
            turn: api.LiteRtLmNpuTurnPlacement.cpuFallback,
          );
          await client.generated.close();
          await done;
        }
      },
    );
  }

  test('passes LiteRT-LM runtime tuning options to the client', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);
    const modelParams = ModelParams(
      contextSize: 3072,
      preferredBackend: GpuBackend.cpu,
      liteRtLmActivationDataType: LiteRtLmActivationDataType.float16,
      liteRtLmPrefillChunkSize: 128,
      liteRtLmParallelFileSectionLoading: false,
      liteRtLmDispatchLibDir: '/vendor/litert-dispatch',
      numberOfThreads: 4,
    );

    try {
      final modelHandle = await service.loadModel(modelFile.path, modelParams);
      final contextHandle = service.createContext(modelHandle, modelParams);

      final chunks = service
          .generate(
            contextHandle,
            'hello',
            const GenerationParams(maxTokens: 7),
          )
          .toList();

      await fakeClient.generateStarted.future;
      fakeClient.generated.add('done');
      await fakeClient.generated.close();
      await chunks;

      expect(
        fakeClient.lastActivationDataType,
        LiteRtLmActivationDataType.float16,
      );
      expect(fakeClient.lastPrefillChunkSize, 128);
      expect(fakeClient.lastParallelFileSectionLoading, isFalse);
      expect(fakeClient.lastDispatchLibDir, isNull);
      expect(fakeClient.lastNumberOfThreads, 4);
      final report = service.getLoadReport(contextHandle)!;
      expect(report.device, ComputeDevice.cpu);
      expect(report.threads, fakeClient.lastNumberOfThreads);
      expect(report.threadsBatch, isNull);
      expect(report.isProvisional, isFalse);
      expect(report.adjustments, isEmpty);
    } finally {
      service.dispose();
    }
  });

  for (final (params, option, requiredDevice) in [
    (
      const LiteRtLmModelParams(device: ComputeDevice.gpu, prefillChunkSize: 8),
      'prefillChunkSize',
      'CPU',
    ),
    (
      const ModelParams(
        device: ComputeDevice.cpu,
        liteRtLmDispatchLibDir: '/vendor/litert-dispatch',
      ),
      'liteRtLmDispatchLibDir',
      'NPU',
    ),
  ]) {
    test('explicit ${params.device.name} rejects $option at load', () async {
      final service = LiteRtLmService(
        clientFactory: () => fail('Engine initialization must stay lazy.'),
      );
      addTearDown(service.dispose);

      await expectLater(
        service.loadModel(modelFile.path, params),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains(option),
              contains(requiredDevice),
              contains(params.device.name),
            ),
          ),
        ),
      );
    });
  }

  test('passes native chat messages and tools to the client', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      final chunksFuture = service
          .generateChat(
            contextHandle,
            const [
              LlamaChatMessage.fromText(
                role: LlamaChatRole.system,
                text: 'Be concise.',
              ),
              LlamaChatMessage.fromText(
                role: LlamaChatRole.user,
                text: 'hello',
              ),
              LlamaChatMessage.fromText(
                role: LlamaChatRole.assistant,
                text: 'hi',
              ),
              LlamaChatMessage.fromText(
                role: LlamaChatRole.user,
                text: 'weather?',
              ),
            ],
            const GenerationParams(
              maxTokens: 7,
              temp: 0.3,
              topK: 5,
              topP: 0.4,
              seed: 9,
            ),
            tools: [
              ToolDefinition(
                name: 'get_weather',
                description: 'Gets weather.',
                parameters: [
                  ToolParam.string(
                    'city',
                    description: 'City name.',
                    required: true,
                  ),
                ],
                handler: (_) async => 'sunny',
              ).toJson(),
            ],
            chatTemplateKwargs: const {
              'locale': 'en_CA',
              'source_lang_code': 'en',
              'target_lang_code': 'fr',
            },
            templateNow: DateTime.utc(2026, 6, 7, 12),
          )
          .toList();

      await fakeClient.generateStarted.future;
      fakeClient.generated.add('native response');
      await fakeClient.generated.close();

      expect(await chunksFuture, [utf8.encode('native response')]);
      expect(fakeClient.lastOutputTokens, 256);
      expect(fakeClient.lastTemperature, 0.3);
      expect(fakeClient.lastTopK, 5);
      expect(fakeClient.lastTopP, 0.4);
      expect(fakeClient.lastSeed, 9);
      expect(fakeClient.lastNpuBackend, isFalse);

      expect(fakeClient.lastSystemMessage, 'Be concise.');
      expect(fakeClient.lastMessages, [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'hello'},
          ],
        },
        {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'hi'},
          ],
        },
      ]);
      expect(jsonDecode(fakeClient.lastMessageJson!), {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'weather?'},
        ],
      });
      expect(fakeClient.lastTools?.single['function'], {
        'name': 'get_weather',
        'description': 'Gets weather.',
        'parameters': {
          'type': 'object',
          'properties': {
            'city': {'type': 'string', 'description': 'City name.'},
          },
          'required': ['city'],
        },
      });
      expect(fakeClient.lastExtraContext, {
        'locale': 'en_CA',
        'source_lang_code': 'en',
        'target_lang_code': 'fr',
        'now': '2026-06-07T12:00:00.000Z',
        'enable_thinking': true,
      });
    } finally {
      service.dispose();
    }
  });

  for (final entry in <(String, List<String>, String?)>[
    ('absent', [], null),
    ('empty', ['', ' \n\t '], null),
    (
      'multiple',
      ['  Remember "cedar17".\nKeep case.  ', ' ', '안녕'],
      'Remember "cedar17".\nKeep case.\n안녕',
    ),
    (
      'literal JSON',
      ['{"role":"system","content":[{"type":"text","text":"cedar17"}]}'],
      '{"role":"system","content":[{"type":"text","text":"cedar17"}]}',
    ),
  ]) {
    test('native chat passes ${entry.$1} system text unchanged', () async {
      final client = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => client);
      const params = ModelParams(preferredBackend: GpuBackend.cpu);
      try {
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);
        final pending = service.generateChat(context, [
          for (final text in entry.$2)
            LlamaChatMessage.fromText(role: LlamaChatRole.system, text: text),
          const LlamaChatMessage.fromText(
            role: LlamaChatRole.user,
            text: 'What is the code?',
          ),
        ], const GenerationParams(maxTokens: 32)).toList();
        await client.generateStarted.future;
        client.generated.add('cedar17');
        await client.generated.close();
        expect(await pending, [utf8.encode('cedar17')]);
        expect(client.lastSystemMessage, entry.$3);
        expect(client.lastMessages, isNull);
        expect(jsonDecode(client.lastMessageJson!), {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'What is the code?'},
          ],
        });
      } finally {
        service.dispose();
      }
    });
  }

  Future<(List<Map<String, dynamic>>?, Object?)> nativeChatPayload(
    List<LlamaChatMessage> messages,
  ) async {
    final client = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => client);
    const params = ModelParams(preferredBackend: GpuBackend.cpu);
    try {
      final model = await service.loadModel(modelFile.path, params);
      final context = service.createContext(model, params);
      final pending = service
          .generateChat(context, messages, const GenerationParams(maxTokens: 8))
          .toList();
      await client.generateStarted.future;
      await client.generated.close();
      await pending;
      return (client.lastMessages, jsonDecode(client.lastMessageJson!));
    } finally {
      service.dispose();
    }
  }

  test('native chat accepts thinking-only assistant history', () async {
    final (history, _) = await nativeChatPayload(const [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'What is 2+2?'),
      LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [LlamaThinkingContent('Add two and two.')],
      ),
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Try again.'),
    ]);

    expect(
      () => LiteRtLmV1ConversationSettings(messages: history),
      returnsNormally,
    );
    expect(history?.last, {
      'role': 'assistant',
      'content': '',
      'reasoning_content': 'Add two and two.',
    });
  });

  const weatherCall = LlamaToolCallContent(
    id: 'call_0',
    name: 'get_weather',
    arguments: {'city': 'Montréal'},
    rawJson: '{"city":"Montréal"}',
  );
  const weather = {'city': 'Montréal', 'temperature_celsius': 17};

  for (final entry in <(String, Object?)>[
    ('Map', weather),
    ('String', jsonEncode(weather)),
  ]) {
    test('native chat sends a ${entry.$1} tool result as a LiteRT-LM '
        'tool_response', () async {
      final (history, active) = await nativeChatPayload([
        const LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: 'Weather in Montréal?',
        ),
        const LlamaChatMessage.withContent(
          role: LlamaChatRole.assistant,
          content: [weatherCall],
        ),
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              id: 'call_0',
              name: 'get_weather',
              result: entry.$2,
            ),
          ],
        ),
        const LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: 'Reply with only the number.',
        ),
      ]);
      expect(history, [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Weather in Montréal?'},
          ],
        },
        {
          'role': 'assistant',
          'content': '',
          'tool_calls': [
            {
              'type': 'function',
              'function': {
                'name': 'get_weather',
                'arguments': {'city': 'Montréal'},
              },
            },
          ],
        },
        {
          'role': 'tool',
          'content': [
            {
              'type': 'tool_response',
              'name': 'get_weather',
              'response': entry.$2,
            },
          ],
        },
      ]);
      expect(active, {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'Reply with only the number.'},
        ],
      });
    });
  }

  test('native chat keeps every tool result and assistant text, thinking '
      'and calls', () async {
    const messages = [
      LlamaChatMessage.fromText(
        role: LlamaChatRole.user,
        text: 'Weather in Montréal and Paris?',
      ),
      LlamaChatMessage.withContent(
        role: LlamaChatRole.assistant,
        content: [
          LlamaThinkingContent('Two cities.'),
          LlamaTextContent('Checking '),
          LlamaTextContent('both.'),
          weatherCall,
          LlamaToolCallContent(
            name: 'get_weather',
            arguments: {'city': 'Paris'},
            rawJson: '{"city": "Paris"}',
          ),
        ],
      ),
      LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: [
          LlamaToolResultContent(
            id: 'call_0',
            name: 'get_weather',
            result: weather,
          ),
          LlamaToolResultContent(name: 'get_weather', result: 'Paris: 21'),
        ],
      ),
    ];
    final (history, active) = await nativeChatPayload(messages);
    expect(history?.last, {
      'role': 'assistant',
      'content': 'Checking both.',
      'reasoning_content': 'Two cities.',
      'tool_calls': [
        {
          'type': 'function',
          'function': {
            'name': 'get_weather',
            'arguments': {'city': 'Montréal'},
          },
        },
        {
          'type': 'function',
          'function': {
            'name': 'get_weather',
            'arguments': {'city': 'Paris'},
          },
        },
      ],
    });
    expect(active, {
      'role': 'tool',
      'content': [
        {'type': 'tool_response', 'name': 'get_weather', 'response': weather},
        {
          'type': 'tool_response',
          'name': 'get_weather',
          'response': 'Paris: 21',
        },
      ],
    });

    final shown = await ChatTemplateRenderer.render(
      loadMetadata: () async => const {
        'tokenizer.chat_template': '{{ messages[1:] | tojson }}',
        parsingChatTemplateMetadataKey: '{{ messages[0].content }}',
        runtimeToolPartsMetadataKey: 'true',
      },
      tokenize: (_, {bool addSpecial = true}) async => const [],
      messages: messages,
      renderRuntimePrompt: true,
    );
    expect(jsonDecode(shown.prompt), [history?.last, active]);
  });

  group('native tool-call constraints', () {
    final validTool = ToolDefinition(
      name: 'set_mode',
      description: 'Sets mode.',
      parameters: [
        ToolParam.enumType('mode', values: ['alpha', 'beta']),
      ],
    ).toJson();

    for (final turn in nonDefaultTurns) {
      test('capabilities keeps the active ${turn.mode} engine', () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
          jsonSchemaSupport: true,
        );
        final handshake = ReceivePort();
        addTearDown(handshake.close);
        runLiteRtLmWorkerForTesting(
          handshake.sendPort,
          LiteRtLmService(
            runtimeClientFactory: () => fake,
            jsonSchemaQualifiedBackends: () => {'cpu'},
          ),
          exitOnDispose: false,
        );
        final worker = await handshake.first as SendPort;
        final engine = api.LlamaEngine(
          NativeAutoBackend(
            liteRtLmFactory: () => LiteRtLmBackend(initialSendPort: worker),
          ),
        );
        addTearDown(engine.dispose);
        await engine.loadModel(
          (await modelFile.copy(
            '${tempDir.path}/gemma-4-E2B-it.litertlm',
          )).path,
          modelParams: const ModelParams(device: ComputeDevice.cpu),
        );

        await engine.create(turn.messages, params: turn.params).drain<void>();
        final capabilities = await engine.capabilities;
        expect(capabilities.supportsStructuredOutput, isTrue);
        expect(capabilities.supportsConstrainedToolCalling, isTrue);
        await engine.create(turn.messages, params: turn.params).drain<void>();

        expect(fake.engineInits, [
          (turn.params.isSpeculativeDecodingEnabled, turn.visionBackend),
        ]);
        expect(fake.lastAudioBackend, turn.audioBackend);
      });
    }

    test(
      'learns unsupported tool constraints after a failed turn engine build',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: false,
          modelLacksToolConstraints: true,
        );
        final handshake = ReceivePort();
        addTearDown(handshake.close);
        runLiteRtLmWorkerForTesting(
          handshake.sendPort,
          LiteRtLmService(runtimeClientFactory: () => fake),
          exitOnDispose: false,
        );
        final worker = await handshake.first as SendPort;
        final engine = api.LlamaEngine(
          NativeAutoBackend(
            liteRtLmFactory: () => LiteRtLmBackend(initialSendPort: worker),
          ),
        );
        addTearDown(engine.dispose);
        final loadParams = const ModelParams(device: ComputeDevice.cpu);
        final qwen = await modelFile.copy(
          '${tempDir.path}/Qwen3-0.6B.litertlm',
        );
        await engine.loadModel(qwen.path, modelParams: loadParams);
        const messages = [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Set mode'),
        ];
        const params = GenerationParams(maxTokens: 32);
        Future<void> requiredTurn() => engine
            .create(
              messages,
              params: const GenerationParams(
                maxTokens: 32,
                speculativeDecoding: true,
              ),
              tools: [
                ToolDefinition(
                  name: 'set_mode',
                  description: 'Sets mode.',
                  parameters: const [],
                ),
              ],
              toolChoice: ToolChoice.required,
            )
            .drain<void>();

        final buildError = LiteRtLmEngineCreateError('no drafter');
        fake.initializeError = buildError;
        await expectLater(
          requiredTurn(),
          throwsA(isA<api.LlamaUnsupportedException>()),
        );
        expect(fake.engineInits, [(true, null)]);
        expect(fake.probes, isEmpty);

        fake.initializeError = null;
        await engine.create(messages, params: params).drain<void>();
        fake.initializeError = buildError;
        for (var retry = 0; retry < 2; retry++) {
          await expectLater(
            requiredTurn(),
            throwsA(isA<api.LlamaUnsupportedException>()),
          );
          await engine.create(messages, params: params).drain<void>();
          expect(fake.engineInits, [(true, null), (false, null)]);
          expect(fake.probes, hasLength(1));
        }

        fake.initializeError = null;
        fake.probeAnswer = true;
        fake.modelLacksToolConstraints = false;
        final nextModel = await modelFile.copy(
          '${tempDir.path}/Gemma4-E2B.litertlm',
        );
        await engine.unloadModel();
        await engine.loadModel(nextModel.path, modelParams: loadParams);
        await requiredTurn();
        expect(fake.engineInits, [(true, null), (false, null), (true, null)]);
        expect(fake.sentToolChoices.last, '"required"');
      },
    );

    for (final (name, cold, supportsTools, recoveryFails) in [
      ('warm Qwen', false, false, false),
      ('cold Qwen', true, false, false),
      ('failed recovery', true, false, true),
      ('inconclusive recovery', true, false, false),
      ('failed probe', true, false, false),
      ('supported model', false, true, false),
    ]) {
      test(
        'consecutive required probes recover or report the current error: $name',
        () async {
          final fake = _ToolConstraintRuntimeClient(
            probeSupported: true,
            probeAnswer: supportsTools,
            modelLacksToolConstraints:
                !supportsTools && name != 'inconclusive recovery',
          );
          final service = LiteRtLmService(runtimeClientFactory: () => fake);
          addTearDown(service.dispose);
          const loadParams = ModelParams(device: ComputeDevice.cpu);
          final model = await service.loadModel(modelFile.path, loadParams);
          final context = service.createContext(model, loadParams);
          const plain = GenerationParams(maxTokens: 32);
          const speculative = GenerationParams(
            maxTokens: 32,
            speculativeDecoding: true,
          );
          final vision = name == 'warm Qwen';
          final messages = [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                const LlamaTextContent('Set mode'),
                if (vision)
                  LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
              ],
            ),
          ];
          Future<void> plainTurn() =>
              service.generateChat(context, messages, plain).drain<void>();
          Future<bool> admission() => service.probeNativeToolCallConstraints(
            tools: [validTool],
            toolChoice: ToolChoice.required,
            turn: (params: speculative, maxNumImages: null, enableAudio: false),
          );

          if (!cold) await plainTurn();
          final initialBuilds = fake.engineInits.length;
          fake.beforeInitialize = () async {
            if (fake.engineInits.last.$1) {
              throw LiteRtLmEngineCreateError('original build failure');
            }
            if (recoveryFails) {
              throw LiteRtLmEngineCreateError('recovery build failure');
            }
          };
          final original = throwsA(
            isA<UnsupportedError>().having(
              (error) => '$error',
              'error',
              contains('original build failure'),
            ),
          );
          if (vision) {
            expect(await admission(), isFalse);
            expect(await admission(), isFalse);
            expect(fake.engineInits, [(false, 'cpu')]);
            expect(fake.probes, hasLength(1));
            return;
          }
          await expectLater(admission(), original);
          expect(fake.engineInits.skip(initialBuilds), [(true, null)]);
          expect(fake.probes, hasLength(supportsTools ? 1 : 0));

          if (name == 'failed probe') {
            fake.probeError = LlamaInferenceException('probe failed');
          }
          if (recoveryFails ||
              name == 'inconclusive recovery' ||
              name == 'failed probe') {
            final rejection = throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('"set_mode"'),
              ),
            );
            if (recoveryFails) {
              await expectLater(
                admission(),
                throwsA(
                  isA<LlamaModelException>().having(
                    (error) => error.message,
                    'message',
                    contains('recovery build failure'),
                  ),
                ),
              );
              await expectLater(admission(), original);
              expect(fake.engineInits.skip(initialBuilds), [
                (true, null),
                (false, null),
                (true, null),
              ]);
              expect(fake.probes, isEmpty);
              return;
            }
            final probeFailure = throwsA(
              isA<LlamaInferenceException>().having(
                (error) => error.message,
                'message',
                'probe failed',
              ),
            );
            for (var i = 0; i < 3; i++) {
              await expectLater(
                admission(),
                name == 'inconclusive recovery' ? rejection : probeFailure,
              );
            }
            expect(fake.engineInits.skip(initialBuilds), [
              (true, null),
              (false, null),
            ]);
            expect(fake.probes, hasLength(3));
            return;
          }

          if (supportsTools) {
            fake.beforeInitialize = null;
            expect(await admission(), isTrue);
            expect(fake.engineInits.skip(initialBuilds), [
              (true, null),
              (true, null),
            ]);
            await service
                .generateChat(
                  context,
                  messages,
                  speculative,
                  tools: [validTool],
                  toolChoice: ToolChoice.required,
                )
                .drain<void>();
            expect(fake.sentToolChoices.last, '"required"');
            return;
          }

          expect(await admission(), isFalse);
          expect(await admission(), isFalse);
          await plainTurn();
          expect(fake.engineInits.skip(initialBuilds), [
            (true, null),
            (false, null),
          ]);
          expect(fake.probes, hasLength(1));
        },
      );
    }

    for (final (tool, parameter) in [
      ('set_"mode', 'mode'),
      ('set_\nmode', 'mode'),
      ('set_mode', 'mo"de'),
      ('set_mode', 'mo\nde'),
      ('set mode', 'mode'),
      ('set/mode', 'mode'),
      ('é_mode', 'mode'),
      ('1mode', 'mode'),
    ]) {
      final name = tool == 'set_mode'
          ? 'parameter ${jsonEncode(parameter)}'
          : 'tool ${jsonEncode(tool)}';
      test(
        'Gemma required admission rejects declined constraints: $name',
        () async {
          final fake = _ToolConstraintRuntimeClient(
            probeSupported: true,
            probeAnswer: false,
          );
          final handshake = ReceivePort();
          addTearDown(handshake.close);
          runLiteRtLmWorkerForTesting(
            handshake.sendPort,
            LiteRtLmService(runtimeClientFactory: () => fake),
            exitOnDispose: false,
          );
          final worker = await handshake.first as SendPort;
          final engine = api.LlamaEngine(
            NativeAutoBackend(
              liteRtLmFactory: () => LiteRtLmBackend(initialSendPort: worker),
            ),
          );
          addTearDown(engine.dispose);
          final gemma = await modelFile.copy(
            '${tempDir.path}/gemma-4-E2B-it.litertlm',
          );
          await engine.loadModel(
            gemma.path,
            modelParams: const ModelParams(device: ComputeDevice.cpu),
          );
          const messages = [
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Set mode',
            ),
          ];
          final tools = [
            ToolDefinition(
              name: tool,
              description: 'Sets mode.',
              parameters: [ToolParam.string(parameter, required: true)],
            ),
          ];

          final namedError = [
            tool,
            parameter,
          ].any((name) => name.contains('"') || name.contains('\n'));
          final chunks = <api.LlamaCompletionChunk>[];
          await expectLater(
            engine
                .create(messages, tools: tools, toolChoice: ToolChoice.required)
                .map((chunk) {
                  chunks.add(chunk);
                  return chunk;
                })
                .drain<void>(),
            throwsA(
              isA<api.LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                namedError
                    ? contains(name)
                    : allOf(
                        contains('rejected the tool definitions'),
                        contains(jsonEncode(tool)),
                      ),
              ),
            ),
          );
          expect(chunks, isEmpty);
          expect(fake.sentToolChoices, isEmpty);
          expect(fake.probes, hasLength(1));

          final auto = await engine.complete(
            messages,
            tools: tools,
            toolChoice: ToolChoice.auto,
          );
          expect(auto.text, 'ok');
          expect(fake.conversationConstraints, [false]);
          expect(fake.sentToolChoices, [null]);
        },
      );
    }

    test(
      'required without tools still generates text, including in ChatSession',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        );
        final handshake = ReceivePort();
        addTearDown(handshake.close);
        runLiteRtLmWorkerForTesting(
          handshake.sendPort,
          LiteRtLmService(runtimeClientFactory: () => fake),
          exitOnDispose: false,
        );
        final engine = api.LlamaEngine(
          LiteRtLmBackend(initialSendPort: await handshake.first as SendPort),
        );
        addTearDown(engine.dispose);
        final gemma = await modelFile.copy(
          '${tempDir.path}/gemma-4-E2B-it.litertlm',
        );
        await engine.loadModel(
          gemma.path,
          modelParams: const ModelParams(device: ComputeDevice.cpu),
        );
        const user = LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: 'Say hello',
        );
        for (final tools in <List<ToolDefinition>?>[null, []]) {
          final result = await engine.complete(
            [user],
            tools: tools,
            toolChoice: ToolChoice.required,
          );
          expect(result.text, 'ok');
          final session = api.ChatSession(engine, maxContextTokens: 128);
          final reply = await session.send(
            'Say hello',
            tools: tools,
            toolChoice: ToolChoice.required,
          );
          expect(reply.text, 'ok');
        }
        expect(fake.probes, isEmpty);

        final tools = [
          ToolDefinition(
            name: 'set_mode',
            description: 'Sets mode.',
            parameters: const [],
          ),
        ];
        for (final (messages, parallel, advice) in [
          ([user], true, 'Set parallelToolCalls to false'),
          (
            const [
              LlamaChatMessage.fromText(
                role: LlamaChatRole.system,
                text: 'System only',
              ),
            ],
            false,
            'End the turn with a user message or tool result',
          ),
        ]) {
          await expectLater(
            engine.complete(
              messages,
              tools: tools,
              toolChoice: ToolChoice.required,
              parallelToolCalls: parallel,
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains(advice),
              ),
            ),
          );
        }
        expect(fake.probes, isEmpty);
      },
    );

    test(
      'rejected names report the nested schema location on both native entry points',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: false,
        );
        final service = LiteRtLmService(runtimeClientFactory: () => fake);
        addTearDown(service.dispose);
        const loadParams = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(modelFile.path, loadParams);
        final context = service.createContext(model, loadParams);
        const params = GenerationParams(maxTokens: 32);
        const messages = [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Set mode'),
        ];

        for (final (keyword, container, property) in [
          ('properties', 'outer', 'in"ner'),
          ('items', '', 'array\nkey'),
          ('anyOf', '0', 'any"key'),
          ('oneOf', '0', 'one\nkey'),
          ('allOf', '0', 'all"key'),
          (r'$defs', 'shared', 'def\nkey'),
          ('additionalProperties', '', 'add"key'),
        ]) {
          final child = {
            'properties': {
              property: {'type': 'string'},
            },
          };
          final schema = {
            keyword: switch (container) {
              '' => child,
              '0' => [child],
              _ => {container: child},
            },
          };
          final tools = <Map<String, dynamic>>[
            {'name': 'set_mode', 'parameters': schema},
          ];
          final ancestor = container.isEmpty ? keyword : '$keyword/$container';
          final matcher = throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains(
                  'parameter ${jsonEncode(property)} of tool "set_mode"',
                ),
                contains(
                  jsonEncode('parameters/$ancestor/properties/$property'),
                ),
              ),
            ),
          );
          await expectLater(
            service.probeNativeToolCallConstraints(
              tools: tools,
              toolChoice: ToolChoice.required,
              turn: (params: params, maxNumImages: null, enableAudio: false),
            ),
            matcher,
          );
          await expectLater(
            service
                .generateChat(
                  context,
                  messages,
                  params,
                  tools: tools,
                  toolChoice: ToolChoice.required,
                )
                .drain<void>(),
            matcher,
          );
        }
        expect(fake.sentToolChoices, isEmpty);

        final suspect = <Map<String, dynamic>>[
          {'name': 'set_\nmode'},
        ];
        fake.modelLacksToolConstraints = true;
        expect(
          await service.probeNativeToolCallConstraints(
            tools: suspect,
            toolChoice: ToolChoice.required,
            turn: (params: params, maxNumImages: null, enableAudio: false),
          ),
          isFalse,
        );
        final refreshedModel = await service.loadModel(
          modelFile.path,
          loadParams,
        );
        final refreshedContext = service.createContext(
          refreshedModel,
          loadParams,
        );
        fake.modelLacksToolConstraints = false;
        fake.probeAnswer = true;
        expect(
          await service.probeNativeToolCallConstraints(
            tools: suspect,
            toolChoice: ToolChoice.required,
            turn: (params: params, maxNumImages: null, enableAudio: false),
          ),
          isTrue,
        );
        await service
            .generateChat(
              refreshedContext,
              messages,
              params,
              tools: suspect,
              toolChoice: ToolChoice.required,
            )
            .drain<void>();
        expect(fake.sentToolChoices.single, '"required"');
      },
    );

    Future<bool> probeRequired(
      LiteRtLmService service, {
      GenerationParams params = const GenerationParams(),
      int? maxNumImages,
    }) => service.probeNativeToolCallConstraints(
      tools: [validTool],
      toolChoice: ToolChoice.required,
      turn: (params: params, maxNumImages: maxNumImages, enableAudio: false),
    );

    test(
      'required retries after an admission and recovery cache failure',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        );
        final service = LiteRtLmService(runtimeClientFactory: () => fake);
        addTearDown(service.dispose);
        await service.loadModel(
          modelFile.path,
          const ModelParams(device: ComputeDevice.cpu),
        );
        const params = GenerationParams(maxTokens: 32);
        Future<bool> probe([GenerationParams turnParams = params]) =>
            probeRequired(service, params: turnParams);

        fake.initializeError = LiteRtLmEngineCreateError('initial cache error');
        await expectLater(probe(), throwsA(isA<LlamaModelException>()));
        fake.initializeError = LiteRtLmEngineCreateError(
          'temporary recovery cache error',
        );
        await expectLater(
          probe(),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              contains('temporary recovery cache error'),
            ),
          ),
        );
        fake.initializeError = null;

        const speculative = GenerationParams(speculativeDecoding: true);
        expect(await probe(speculative), isTrue);
        expect(await probe(speculative), isTrue);
        expect(fake.engineInits, [(false, null), (false, null), (true, null)]);
      },
    );

    test(
      'required recovery restores the last working image settings',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        );
        final service = LiteRtLmService(runtimeClientFactory: () => fake);
        addTearDown(service.dispose);
        const load = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(modelFile.path, load);
        final context = service.createContext(model, load);
        const plain = GenerationParams();
        final image = LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3]));
        await service.generateChat(context, [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [image, image, const LlamaTextContent('Set mode')],
          ),
        ], plain).drain<void>();
        expect(fake.engineImageLimits, [2]);
        service.cancelGeneration();

        fake.initializeError = LiteRtLmEngineCreateError('text build failed');
        await expectLater(
          probeRequired(service),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              contains('text build failed'),
            ),
          ),
        );
        expect(fake.probes, isEmpty);

        fake.initializeError = null;
        expect(await probeRequired(service), isTrue);
        expect(fake.engineInits, [
          (false, 'cpu'),
          (false, null),
          (false, 'cpu'),
          (false, null),
        ]);
        expect(fake.engineImageLimits, [2, null, 2, null]);
        expect(fake.probes, hasLength(2));
      },
    );

    for (final previousImageCount in [null, 1]) {
      test(
        'required probe rebuilds for image count $previousImageCount to 2',
        () async {
          final fake = _ToolConstraintRuntimeClient(
            probeSupported: true,
            probeAnswer: true,
          );
          final service = LiteRtLmService(runtimeClientFactory: () => fake);
          addTearDown(service.dispose);
          await service.loadModel(
            modelFile.path,
            const ModelParams(device: ComputeDevice.cpu),
          );
          Future<bool> probe(int? maxNumImages) =>
              probeRequired(service, maxNumImages: maxNumImages);

          expect(await probe(previousImageCount), isTrue);
          expect(await probe(2), isTrue);
          expect(fake.engineInits, [
            (false, previousImageCount == null ? null : 'cpu'),
            (false, 'cpu'),
          ]);
          expect(fake.engineImageLimits, [previousImageCount, 2]);
          expect(fake.probes, hasLength(3));
        },
      );
    }

    test('replacing the model drops pending required recovery', () async {
      final fake =
          _ToolConstraintRuntimeClient(probeSupported: true, probeAnswer: true)
            ..initializeError = LiteRtLmEngineCreateError(
              'first model build failed',
            );
      final service = LiteRtLmService(runtimeClientFactory: () => fake);
      addTearDown(service.dispose);
      const load = ModelParams(device: ComputeDevice.cpu);
      await service.loadModel(modelFile.path, load);
      Future<bool> probe() => probeRequired(
        service,
        params: const GenerationParams(speculativeDecoding: true),
      );

      await expectLater(
        probe(),
        throwsA(
          isA<UnsupportedError>().having(
            (error) => error.message,
            'message',
            contains('first model build failed'),
          ),
        ),
      );
      final replacement = await modelFile.copy(
        '${tempDir.path}/replacement.litertlm',
      );
      await service.loadModel(replacement.path, load);
      fake.initializeError = null;
      expect(await probe(), isTrue);
      expect(fake.engineInits, [(true, null), (true, null)]);
    });

    test(
      'required retries its requested settings after a recovery lock fails',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        )..initializeError = LiteRtLmEngineCreateError('first build failed');
        final lockError = StateError('recovery cache lock failed');
        var failLock = false;
        final service = LiteRtLmService(
          runtimeClientFactory: () => fake,
          cacheCreationLocker: (path, {required throwIfCancelled}) async {
            if (failLock) throw lockError;
            return acquireModelCacheEntryLock(
              path,
              throwIfCancelled: throwIfCancelled,
            );
          },
        );
        addTearDown(service.dispose);
        await service.loadModel(
          modelFile.path,
          ModelParams(
            device: ComputeDevice.cpu,
            liteRtLmCacheDir: tempDir.path,
          ),
        );
        await expectLater(
          probeRequired(service),
          throwsA(isA<LlamaModelException>()),
        );

        failLock = true;
        await expectLater(probeRequired(service), throwsA(same(lockError)));
        expect(fake.engineInits, [(false, null)]);

        failLock = false;
        fake.initializeError = null;
        expect(
          await probeRequired(
            service,
            params: const GenerationParams(speculativeDecoding: true),
          ),
          isTrue,
        );
        expect(fake.engineInits, [(false, null), (true, null)]);
      },
    );

    test(
      'valid required turn builds after cancelled recovery and failed plain settings',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        );
        final service = LiteRtLmService(runtimeClientFactory: () => fake);
        addTearDown(service.dispose);
        const load = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(modelFile.path, load);
        final context = service.createContext(model, load);
        const speculative = GenerationParams(speculativeDecoding: true);
        const plain = GenerationParams(maxTokens: 32);
        Future<bool> probe(GenerationParams params) =>
            service.probeNativeToolCallConstraints(
              tools: [validTool],
              toolChoice: ToolChoice.required,
              turn: (params: params, maxNumImages: null, enableAudio: false),
            );
        fake.beforeInitialize = () async {
          if (fake.engineInits.last.$1) {
            throw LiteRtLmEngineCreateError('no drafter');
          }
          if (fake.engineInits.length == 2) service.cancelToolConstraintProbe();
        };
        await expectLater(probe(speculative), throwsA(isA<UnsupportedError>()));
        await expectLater(
          probe(speculative),
          throwsA(isA<NativeToolConstraintProbeCancelled>()),
        );
        await expectLater(
          service.generateChat(context, const [
            LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello'),
          ], speculative).drain<void>(),
          throwsA(isA<UnsupportedError>()),
        );

        expect(await probe(plain), isTrue);
        expect(fake.engineInits, [
          (true, null),
          (false, null),
          (true, null),
          (false, null),
        ]);
      },
    );

    for (final supportsTools in [false, true]) {
      test(
        'mixed turn sequences with processor support $supportsTools',
        () async {
          var failedBuilds = 0;
          for (var seed = 0; seed < 12; seed++) {
            final random = Random(seed);
            final fake = _ToolConstraintRuntimeClient(
              probeSupported: true,
              probeAnswer: supportsTools,
              modelLacksToolConstraints: !supportsTools,
            );
            final service = LiteRtLmService(runtimeClientFactory: () => fake);
            const load = ModelParams(device: ComputeDevice.cpu);
            final model = await service.loadModel(modelFile.path, load);
            final context = service.createContext(model, load);
            const text = LlamaTextContent('Set mode');
            var live = false;
            var cancelBuild = false;
            (bool, bool)? engineSettings;
            fake.onDispose = () {
              live = false;
              engineSettings = null;
            };
            fake.beforeInitialize = () async {
              expect(live, isFalse, reason: 'seed $seed');
              live = true;
              final (speculate, vision) = fake.engineInits.last;
              if (fake.initializeError == null) {
                engineSettings = (speculate, vision != null);
              } else {
                failedBuilds++;
              }
              if (cancelBuild) service.cancelToolConstraintProbe();
            };

            var refused = false;
            try {
              for (var step = 0; step < 24; step++) {
                final action = random.nextInt(6);
                final speculate = random.nextBool();
                final params = GenerationParams(speculativeDecoding: speculate);
                if (action < 3) {
                  final image = action != 0;
                  await service.generateChat(context, [
                    LlamaChatMessage.withContent(
                      role: LlamaChatRole.user,
                      content: [
                        text,
                        if (image)
                          LlamaImageContent(
                            bytes: Uint8List.fromList([1, 2, 3]),
                          ),
                      ],
                    ),
                  ], params).drain<void>();
                  if (action == 2) {
                    service.cancelGeneration();
                    engineSettings = null;
                  }
                } else {
                  final before = fake.engineInits.length;
                  final previousSettings = engineSettings;
                  final reason = 'seed $seed, step $step';
                  final failBuild = action == 5;
                  const buildFailure = 'injected engine build failure';
                  cancelBuild = action == 3;
                  if (failBuild) {
                    fake.initializeError = LiteRtLmEngineCreateError(
                      buildFailure,
                    );
                  }
                  bool? result;
                  try {
                    result = await probeRequired(service, params: params);
                  } on NativeToolConstraintProbeCancelled {
                    expect(cancelBuild, isTrue, reason: reason);
                  } catch (error) {
                    final message = switch (error) {
                      LlamaModelException(:final message) => message,
                      UnsupportedError(:final message) => message,
                      _ => null,
                    };
                    expect(
                      message,
                      contains(buildFailure),
                      reason: '$reason: $error',
                    );
                    expect(failBuild, isTrue, reason: '$reason: $error');
                    expect(
                      fake.engineInits.length,
                      greaterThan(before),
                      reason: reason,
                    );
                  } finally {
                    cancelBuild = false;
                    fake.initializeError = null;
                  }
                  if (result != null) {
                    expect(result, supportsTools, reason: reason);
                    if (failBuild) {
                      expect(
                        fake.engineInits,
                        hasLength(before),
                        reason: reason,
                      );
                    }
                  }
                  final builds = fake.engineInits.length - before;
                  if (!supportsTools) {
                    // Before the first refusal, main could create one engine
                    // when settings differ or a cancelled image invalidated it.
                    final allowed =
                        refused || previousSettings == (speculate, false)
                        ? 0
                        : 1;
                    expect(builds, lessThanOrEqualTo(allowed), reason: reason);
                  }
                  if (result == false) refused = true;
                }
              }
              final before = fake.engineInits.length;
              expect(
                await probeRequired(service),
                supportsTools,
                reason: 'seed $seed, final turn',
              );
              if (refused) expect(fake.engineInits, hasLength(before));
            } finally {
              service.dispose();
            }
            expect(live, isFalse);
          }
          expect(failedBuilds, greaterThan(0));
        },
      );
    }

    for (final scenario in [
      'rejected recovery probe',
      'rejected probe after a plain turn',
      'failed recovery build',
      'cancelled image replacement',
      'failed speculative plain turn',
    ]) {
      test('supported model after recovery: $scenario', () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        );
        final service = LiteRtLmService(runtimeClientFactory: () => fake);
        addTearDown(service.dispose);
        const load = ModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(modelFile.path, load);
        final context = service.createContext(model, load);
        const plain = GenerationParams(maxTokens: 32);
        const speculative = GenerationParams(
          maxTokens: 32,
          speculativeDecoding: true,
        );
        const messages = [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Set mode'),
        ];
        var failRecovery = false;
        Future<void> initialize() async {
          if (fake.engineInits.last.$1) {
            throw LiteRtLmEngineCreateError('no drafter');
          }
          if (failRecovery) {
            throw LiteRtLmEngineCreateError('temporary init failure');
          }
        }

        fake.beforeInitialize = initialize;
        final original = throwsA(
          isA<UnsupportedError>().having(
            (error) => '$error',
            'message',
            contains('no drafter'),
          ),
        );
        Future<bool> probe(
          GenerationParams params, [
          List<Map<String, dynamic>>? tools,
        ]) => service.probeNativeToolCallConstraints(
          tools: tools ?? [validTool],
          toolChoice: ToolChoice.required,
          turn: (params: params, maxNumImages: null, enableAudio: false),
        );
        Future<void> plainTurn([GenerationParams params = plain]) =>
            service.generateChat(context, messages, params).drain<void>();

        await expectLater(probe(speculative), original);

        switch (scenario) {
          case 'rejected recovery probe':
          case 'rejected probe after a plain turn':
            final warm = scenario == 'rejected probe after a plain turn';
            if (warm) await plainTurn();
            final invalid = warm ? 'set_"mode' : 'set mode';
            fake.probeAnswer = false;
            await expectLater(
              probe(plain, [
                {'name': invalid},
              ]),
              throwsA(
                isA<LlamaUnsupportedException>().having(
                  (error) => error.message,
                  'message',
                  contains(jsonEncode(invalid)),
                ),
              ),
            );
            fake.probeAnswer = true;
          case 'failed recovery build':
            failRecovery = true;
            await expectLater(
              probe(speculative),
              throwsA(
                isA<LlamaModelException>().having(
                  (error) => error.message,
                  'message',
                  contains('temporary init failure'),
                ),
              ),
            );
            failRecovery = false;
            expect(await probe(plain), isTrue);
          case 'cancelled image replacement':
          case 'failed speculative plain turn':
            final building = Completer<void>();
            final finish = Completer<void>();
            fake.beforeInitialize = () async {
              building.complete();
              await finish.future;
            };
            final cancelled = expectLater(
              probe(speculative),
              throwsA(isA<NativeToolConstraintProbeCancelled>()),
            );
            await building.future;
            service.cancelToolConstraintProbe();
            finish.complete();
            await cancelled;
            fake.beforeInitialize = initialize;
            if (scenario == 'cancelled image replacement') {
              await service.generateChat(context, [
                LlamaChatMessage.withContent(
                  role: LlamaChatRole.user,
                  content: [
                    LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
                    const LlamaTextContent('Set mode'),
                  ],
                ),
              ], plain).drain<void>();
              service.cancelGeneration();
              final inits = fake.engineInits.length;
              await expectLater(probe(speculative), original);
              expect(fake.probes, isEmpty);
              expect(fake.engineInits, hasLength(inits + 1));
            } else {
              await expectLater(plainTurn(speculative), original);
              expect(await probe(plain), isTrue);
            }
            await plainTurn();
        }

        final builds = fake.engineInits.length;
        for (var i = 0; i < 2; i++) {
          expect(await probe(plain), isTrue);
        }
        expect(fake.engineInits, hasLength(builds));
        await plainTurn();
        expect(await probe(plain), isTrue);
        expect(fake.engineInits, hasLength(builds));

        for (var i = 1; i <= 2; i++) {
          await expectLater(probe(speculative), original);
          expect(fake.engineInits, hasLength(builds + i));
        }
      });
    }

    test(
      'tool rejection diagnostics bound listed names and schema paths',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: false,
        );
        final service = LiteRtLmService(runtimeClientFactory: () => fake);
        addTearDown(service.dispose);
        await service.loadModel(
          modelFile.path,
          const ModelParams(device: ComputeDevice.cpu),
        );
        Future<String> reject(List<Map<String, dynamic>> tools) async {
          try {
            await service.probeNativeToolCallConstraints(
              tools: tools,
              toolChoice: ToolChoice.required,
              turn: (
                params: const GenerationParams(maxTokens: 32),
                maxNumImages: null,
                enableAudio: false,
              ),
            );
            fail('Expected rejection');
          } on LlamaUnsupportedException catch (error) {
            return error.message;
          }
        }

        final many = await reject([
          for (var i = 0; i < 100; i++) {'name': 'tool $i ${'x' * 500}'},
        ]);
        expect(
          many,
          allOf(
            hasLength(lessThan(512)),
            contains('"tool 0'),
            contains('and 96 more'),
          ),
        );
        final truncated = await reject([
          {'name': '${'x' * 100}"after'},
        ]);
        expect(truncated, contains('beyond the displayed prefix'));

        var schema = <String, Object>{
          'properties': {
            'in"ner': {'type': 'string'},
          },
        };
        for (var i = 0; i < 500; i++) {
          schema = {
            'properties': {'child': schema},
          };
        }
        final deep = await reject([
          {'name': 'set_mode', 'parameters': schema},
        ]);
        expect(
          deep,
          allOf(
            hasLength(lessThan(512)),
            contains(jsonEncode('in"ner')),
            contains('parameters/properties/child'),
          ),
        );
      },
    );

    test(
      'cancelling repeated recovery lock waits does not start a build',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: false,
          modelLacksToolConstraints: true,
        )..initializeError = LiteRtLmEngineCreateError('first build failed');
        var cancelBeforeLock = false;
        late final LiteRtLmService service;
        service = LiteRtLmService(
          runtimeClientFactory: () => fake,
          cacheCreationLocker: (path, {required throwIfCancelled}) async {
            if (cancelBeforeLock) service.cancelToolConstraintProbe();
            throwIfCancelled();
            return acquireModelCacheEntryLock(
              path,
              throwIfCancelled: throwIfCancelled,
            );
          },
        );
        addTearDown(service.dispose);
        await service.loadModel(
          modelFile.path,
          ModelParams(
            device: ComputeDevice.cpu,
            liteRtLmCacheDir: tempDir.path,
          ),
        );
        Future<bool> probe() => service.probeNativeToolCallConstraints(
          tools: [validTool],
          toolChoice: ToolChoice.required,
          turn: (
            params: const GenerationParams(speculativeDecoding: true),
            maxNumImages: null,
            enableAudio: false,
          ),
        );

        await expectLater(probe(), throwsA(isA<UnsupportedError>()));
        cancelBeforeLock = true;
        for (var i = 0; i < 3; i++) {
          await expectLater(
            probe(),
            throwsA(isA<NativeToolConstraintProbeCancelled>()),
          );
        }
        expect(fake.engineInits, [(true, null)]);
        expect(fake.probes, isEmpty);
        cancelBeforeLock = false;
        fake.initializeError = null;
        for (var i = 0; i < 3; i++) {
          expect(await probe(), isFalse);
        }
        expect(fake.engineInits, [(true, null), (false, null)]);
        expect(fake.probes, hasLength(1));
      },
    );

    for (final action in [
      'unload',
      'task',
      'replacement',
      'failed replacement',
      'failed recovery',
      'cancelled probe',
    ]) {
      test('required recovery cancelled with $action', () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: false,
          modelLacksToolConstraints: true,
        )..initializeError = LiteRtLmEngineCreateError('no drafter');
        final service = _RecoveryCancellationService(fake);
        final handshake = ReceivePort();
        addTearDown(handshake.close);
        runLiteRtLmWorkerForTesting(
          handshake.sendPort,
          service,
          exitOnDispose: false,
        );
        final worker = await handshake.first as SendPort;
        final engine = api.LlamaEngine(
          NativeAutoBackend(
            liteRtLmFactory: () => LiteRtLmBackend(initialSendPort: worker),
          ),
        );
        addTearDown(engine.dispose);
        final model = await modelFile.copy(
          '${tempDir.path}/Qwen3-0.6B.litertlm',
        );
        Future<void> load() => engine.loadModel(
          model.path,
          modelParams: const ModelParams(device: ComputeDevice.cpu),
        );
        await load();

        const messages = [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Set mode'),
        ];
        final tools = [
          ToolDefinition(
            name: 'set_mode',
            description: 'Sets mode.',
            parameters: const [],
          ),
        ];
        api.ChatGenerationTask requiredTurn({bool speculative = true}) =>
            engine.createTask(
              messages,
              params: GenerationParams(
                maxTokens: 32,
                speculativeDecoding: speculative,
              ),
              tools: tools,
              toolChoice: ToolChoice.required,
            );

        final initial = await requiredTurn().done;
        expect(initial.error, isA<api.LlamaUnsupportedException>());
        expect(fake.engineInits, [(true, null)]);
        final failedRecovery = action == 'failed recovery';
        fake.initializeError = failedRecovery
            ? LiteRtLmEngineCreateError('recovery build failed')
            : null;

        final building = Completer<void>();
        final finishBuild = Completer<void>();
        fake.beforeInitialize = () {
          if (!building.isCompleted) building.complete();
          return finishBuild.future;
        };
        const patience = Duration(seconds: 3);
        final pending = requiredTurn();
        Future<void>? unloaded;
        try {
          await building.future.timeout(patience);
          expect(fake.engineInits, [(true, null), (false, null)]);
          if (action == 'unload') {
            unloaded = engine.unloadModel();
          } else {
            pending.cancel();
          }
          await service.probeCancelled.future.timeout(patience);
        } finally {
          finishBuild.complete();
        }
        final cancelled = await pending.done.timeout(patience);
        await unloaded?.timeout(patience);
        expect(cancelled.state, api.GenerationTaskState.cancelled);
        expect(cancelled.error, isNull);
        expect(fake.probes, isEmpty);
        expect(fake.sentToolChoices, isEmpty);

        if (action == 'unload') {
          fake.probeAnswer = true;
          fake.modelLacksToolConstraints = false;
          await load();
          final next = await requiredTurn(speculative: false).done;
          expect(
            next.state,
            api.GenerationTaskState.completed,
            reason: '${next.error}',
          );
          expect(fake.engineInits, [
            (true, null),
            (false, null),
            (false, null),
          ]);
          expect(fake.sentToolChoices.single, '"required"');
        } else {
          final replace = action.endsWith('replacement');
          final failedReplacement = action == 'failed replacement';
          if (replace) {
            if (failedReplacement) {
              fake.initializeError = LiteRtLmEngineCreateError(
                'image build failed',
              );
            }
            final imageTurn = engine.complete([
              LlamaChatMessage.withContent(
                role: LlamaChatRole.user,
                content: [
                  LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
                  const LlamaTextContent('Describe this image.'),
                ],
              ),
            ]);
            if (failedReplacement) {
              await expectLater(imageTurn, throwsA(isA<api.LlamaException>()));
            } else {
              expect((await imageTurn).text, 'ok');
            }
            expect(fake.probes, isEmpty);
          }
          final cancelProbe = action == 'cancelled probe';
          if (cancelProbe) {
            fake.probeError = const NativeToolConstraintProbeCancelled();
            final cancelledProbe = await requiredTurn().done;
            expect(cancelledProbe.state, api.GenerationTaskState.cancelled);
            fake.probeError = null;
          }
          final needsNewEngine = failedReplacement || failedRecovery;
          fake.initializeError = needsNewEngine
              ? null
              : LiteRtLmEngineCreateError('no drafter');
          for (var repeat = 0; repeat < 3; repeat++) {
            final refused = await requiredTurn(
              speculative: !needsNewEngine || repeat != 0,
            ).done;
            expect(refused.error, isA<api.LlamaUnsupportedException>());
          }
          expect(fake.engineInits, [
            (true, null),
            (false, null),
            if (replace) (false, 'cpu'),
            if (needsNewEngine) (false, null),
          ]);
          expect(fake.probes, hasLength(cancelProbe ? 2 : 1));
          expect(
            fake.sentToolChoices,
            replace && !failedReplacement ? [null] : isEmpty,
          );
        }
      });
    }

    test(
      'cancellation during failed build release keeps the recovery budget',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        )..initializeError = LiteRtLmEngineCreateError('first build failed');
        var cancelOnRelease = true;
        late final LiteRtLmService service;
        service = LiteRtLmService(
          runtimeClientFactory: () => fake,
          cacheCreationLocker: (path, {required throwIfCancelled}) async {
            final lock = await acquireModelCacheEntryLock(
              path,
              throwIfCancelled: throwIfCancelled,
            );
            return _RecordingLock(
              lock!,
              onRelease: () {
                if (cancelOnRelease) service.cancelToolConstraintProbe();
              },
            );
          },
        );
        addTearDown(service.dispose);
        await service.loadModel(
          modelFile.path,
          ModelParams(
            device: ComputeDevice.cpu,
            liteRtLmCacheDir: tempDir.path,
          ),
        );
        Future<bool> probe() => service.probeNativeToolCallConstraints(
          tools: [validTool],
          toolChoice: ToolChoice.required,
          turn: (
            params: const GenerationParams(
              maxTokens: 32,
              speculativeDecoding: true,
            ),
            maxNumImages: null,
            enableAudio: false,
          ),
        );

        await expectLater(
          probe(),
          throwsA(isA<NativeToolConstraintProbeCancelled>()),
        );
        expect(fake.probes, isEmpty);

        cancelOnRelease = false;
        fake.initializeError = null;
        expect(await probe(), isTrue);
        expect(fake.engineInits, [(true, null), (false, null), (true, null)]);
        expect(fake.probes, hasLength(2));
      },
    );

    for (final action in [
      'task A',
      'subscription A',
      'queued task B',
      'foreign generation',
      'engine',
    ]) {
      test(
        'queued required probe stays scoped when cancelling $action',
        () async {
          final fake = _ToolConstraintRuntimeClient(
            probeSupported: true,
            probeAnswer: true,
          );
          final handshake = ReceivePort();
          addTearDown(handshake.close);
          runLiteRtLmWorkerForTesting(
            handshake.sendPort,
            LiteRtLmService(runtimeClientFactory: () => fake),
            exitOnDispose: false,
          );
          final worker = await handshake.first as SendPort;
          final receivedProbe = Completer<void>();
          final acknowledgedCancel = Completer<void>();
          final relay = ReceivePort();
          addTearDown(relay.close);
          relay.listen((message) {
            worker.send(message);
            if (message is LiteRtLmToolConstraintProbeRequest &&
                message.turn != null &&
                !receivedProbe.isCompleted) {
              receivedProbe.complete();
            }
            if (message is LiteRtLmCancelToolConstraintProbe &&
                !acknowledgedCancel.isCompleted) {
              acknowledgedCancel.complete();
            }
          });
          final engine = api.LlamaEngine(
            NativeAutoBackend(
              liteRtLmFactory: () =>
                  LiteRtLmBackend(initialSendPort: relay.sendPort),
            ),
          );
          addTearDown(engine.dispose);
          final bundle = await modelFile.copy(
            '${tempDir.path}/Gemma4-E2B.litertlm',
          );
          await engine.loadModel(
            bundle.path,
            modelParams: const ModelParams(device: ComputeDevice.cpu),
          );
          const messages = [
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Set mode',
            ),
          ];
          final started = Completer<void>();
          final blocked = StreamController<String>(onListen: started.complete);
          void release() {
            if (!blocked.isClosed) unawaited(blocked.close());
          }

          addTearDown(release);
          fake.nextTurn = blocked.stream;
          fake.onCancel = release;
          late void Function() cancelA;
          if (action == 'subscription A') {
            final subscription = engine.create(messages).listen((_) {});
            addTearDown(subscription.cancel);
            cancelA = () => unawaited(subscription.cancel());
          } else {
            final task = engine.createTask(messages);
            cancelA = task.cancel;
          }
          const patience = Duration(seconds: 5);
          await started.future.timeout(patience);
          final required = engine.createTask(
            messages,
            tools: [
              ToolDefinition(
                name: 'set_mode',
                description: 'Sets mode.',
                parameters: const [],
              ),
            ],
            toolChoice: ToolChoice.required,
          );
          await receivedProbe.future.timeout(patience);
          if (action == 'queued task B') {
            required.cancel();
            await acknowledgedCancel.future.timeout(patience);
            final fence = ReceivePort();
            addTearDown(fence.close);
            worker.send(LiteRtLmLoadReportRequest(fence.sendPort, 0));
            await fence.first.timeout(patience);
            release();
          } else if (action == 'engine') {
            engine.cancelGeneration();
          } else {
            if (action == 'foreign generation') {
              final foreign = ReceivePort();
              final ack = ReceivePort();
              addTearDown(foreign.close);
              addTearDown(ack.close);
              worker.send(
                LiteRtLmCancelGenerationRequest(
                  ack.sendPort,
                  generationPort: foreign.sendPort,
                ),
              );
              await ack.first.timeout(patience);
              expect(blocked.isClosed, isFalse);
            }
            cancelA();
          }
          final outcome = await required.done.timeout(patience);
          if (action == 'queued task B' || action == 'engine') {
            expect(
              outcome.state,
              api.GenerationTaskState.cancelled,
              reason: '${outcome.error}',
            );
            expect(fake.sentToolChoices, [null]);
            expect(fake.probes, isEmpty);
          } else {
            expect(
              outcome.state,
              api.GenerationTaskState.completed,
              reason: '${outcome.error}',
            );
            expect(fake.sentToolChoices, [null, '"required"']);
            expect(fake.conversationConstraints.last, isTrue);
          }
        },
      );
    }

    test('cancelling a queued probe leaves the active probe alone', () async {
      final fake = _ToolConstraintRuntimeClient(
        probeSupported: true,
        probeAnswer: true,
      );
      final waiting = Completer<void>();
      final queued = Completer<void>();
      final cancelled = Completer<void>();
      final handshake = ReceivePort();
      addTearDown(handshake.close);
      runLiteRtLmWorkerForTesting(
        handshake.sendPort,
        LiteRtLmService(
          runtimeClientFactory: () => fake,
          cacheCreationLocker: (path, {required throwIfCancelled}) =>
              acquireModelCacheEntryLock(
                path,
                throwIfCancelled: () {
                  if (!waiting.isCompleted) waiting.complete();
                  throwIfCancelled();
                },
              ),
        ),
        exitOnDispose: false,
      );
      final worker = await handshake.first as SendPort;
      final relay = ReceivePort();
      addTearDown(relay.close);
      var probes = 0;
      relay.listen((message) {
        worker.send(message);
        if (message is LiteRtLmToolConstraintProbeRequest && ++probes == 2) {
          queued.complete();
        }
        if (message is LiteRtLmCancelToolConstraintProbe &&
            !cancelled.isCompleted) {
          cancelled.complete();
        }
      });
      final engine = api.LlamaEngine(
        LiteRtLmBackend(initialSendPort: relay.sendPort),
      );
      addTearDown(engine.dispose);
      final cache = await tempDir.createTemp('creation-cache');
      final model = await modelFile.copy('${tempDir.path}/Gemma4-E2B.litertlm');
      final holder = await _holdCreationLock(
        liteRtLmCacheCreationLockPath(cache.path, 'Gemma4-E2B.litertlm'),
      );
      await engine.loadModel(
        model.path,
        modelParams: ModelParams(
          device: ComputeDevice.cpu,
          liteRtLmCacheDir: cache.path,
        ),
      );
      api.ChatGenerationTask start() => engine.createTask(
        const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Set mode'),
        ],
        tools: [
          ToolDefinition(
            name: 'set_mode',
            description: 'Sets mode.',
            parameters: const [],
          ),
        ],
        toolChoice: ToolChoice.required,
      );

      const patience = Duration(seconds: 5);
      final first = start();
      await waiting.future.timeout(patience);
      final second = start();
      await queued.future.timeout(patience);
      second.cancel();
      await cancelled.future.timeout(patience);
      final fence = ReceivePort();
      addTearDown(fence.close);
      worker.send(LiteRtLmLoadReportRequest(fence.sendPort, 0));
      await fence.first.timeout(patience);
      await holder.release();
      expect(
        (await first.done.timeout(patience)).state,
        api.GenerationTaskState.completed,
      );
      expect(
        (await second.done.timeout(patience)).state,
        api.GenerationTaskState.cancelled,
      );
      expect(fake.sentToolChoices, ['"required"']);
      expect(fake.probes, hasLength(2));
    });

    for (final (name, error, status) in [
      (
        'cancelled',
        const NativeToolConstraintProbeCancelled(),
        api.GenerationTaskState.cancelled,
      ),
      (
        'timeout',
        TimeoutException('probe deadline exceeded'),
        api.GenerationTaskState.failed,
      ),
      (
        'internal error',
        StateError('probe worker failed'),
        api.GenerationTaskState.failed,
      ),
    ]) {
      test('required probe $name cannot run unconstrained chat', () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        )..probeError = error;
        final handshake = ReceivePort();
        addTearDown(handshake.close);
        runLiteRtLmWorkerForTesting(
          handshake.sendPort,
          LiteRtLmService(runtimeClientFactory: () => fake),
          exitOnDispose: false,
        );
        final worker = await handshake.first as SendPort;
        final engine = api.LlamaEngine(
          LiteRtLmBackend(initialSendPort: worker),
        );
        addTearDown(engine.dispose);
        final bundle = await modelFile.copy(
          '${tempDir.path}/Gemma4-E2B.litertlm',
        );
        await engine.loadModel(
          bundle.path,
          modelParams: const ModelParams(device: ComputeDevice.cpu),
        );
        final result = await engine
            .createTask(
              const [
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: 'Set mode',
                ),
              ],
              tools: [
                ToolDefinition(
                  name: 'set_mode',
                  description: 'Sets mode.',
                  parameters: const [],
                ),
              ],
              toolChoice: ToolChoice.required,
            )
            .done;
        expect(result.state, status, reason: '${result.error}');
        expect(fake.sentToolChoices, isEmpty);
      });
    }

    for (final configuration in ['speculation', 'vision', 'audio']) {
      test('first required turn uses one $configuration engine', () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
        );
        final service = LiteRtLmService(runtimeClientFactory: () => fake);
        final handshake = ReceivePort();
        addTearDown(handshake.close);
        runLiteRtLmWorkerForTesting(
          handshake.sendPort,
          service,
          exitOnDispose: false,
        );
        final worker = await handshake.first as SendPort;
        final engine = api.LlamaEngine(
          NativeAutoBackend(
            liteRtLmFactory: () => LiteRtLmBackend(initialSendPort: worker),
          ),
        );
        addTearDown(engine.dispose);
        await engine.loadModel(
          (await modelFile.copy('${tempDir.path}/Gemma4-E2B.litertlm')).path,
          modelParams: const ModelParams(device: ComputeDevice.cpu),
        );
        expect(fake.engineInits, isEmpty);

        await engine
            .create(
              [
                LlamaChatMessage.withContent(
                  role: LlamaChatRole.user,
                  content: [
                    const LlamaTextContent('Set mode'),
                    if (configuration == 'vision')
                      LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
                    if (configuration == 'audio')
                      LlamaAudioContent(bytes: Uint8List.fromList([1, 2, 3])),
                  ],
                ),
              ],
              params: GenerationParams(
                maxTokens: 32,
                speculativeDecoding: configuration == 'speculation',
              ),
              tools: [
                ToolDefinition(
                  name: 'set_mode',
                  description: 'Sets mode.',
                  parameters: const [],
                ),
              ],
              toolChoice: ToolChoice.required,
            )
            .drain<void>();

        expect(fake.probes, hasLength(2));
        expect(fake.sentToolChoices.single, '"required"');
        expect(fake.engineInits, [
          (
            configuration == 'speculation',
            configuration == 'vision' ? 'cpu' : null,
          ),
        ]);
        expect(fake.lastAudioBackend, configuration == 'audio' ? 'cpu' : null);
      });
    }

    for (final stop in [
      'engine',
      'task',
      'subscription',
      'unload',
      'dispose',
    ]) {
      test(
        'required turn cancels while waiting for the cache creation lock via $stop',
        () async {
          final fake = _ToolConstraintRuntimeClient(
            probeSupported: true,
            probeAnswer: true,
          );
          final waitingForLock = Completer<void>();
          final handshake = ReceivePort();
          addTearDown(handshake.close);
          runLiteRtLmWorkerForTesting(
            handshake.sendPort,
            LiteRtLmService(
              runtimeClientFactory: () => fake,
              cacheCreationLocker: (path, {required throwIfCancelled}) =>
                  acquireModelCacheEntryLock(
                    path,
                    throwIfCancelled: () {
                      if (!waitingForLock.isCompleted) {
                        waitingForLock.complete();
                      }
                      throwIfCancelled();
                    },
                  ),
            ),
            exitOnDispose: false,
          );
          api.LlamaEngine createEngine(SendPort worker) => api.LlamaEngine(
            NativeAutoBackend(
              liteRtLmFactory: () => LiteRtLmBackend(initialSendPort: worker),
            ),
          );
          var engine = createEngine(await handshake.first as SendPort);
          addTearDown(engine.dispose);
          final cache = await tempDir.createTemp('creation-cache');
          final lockPath = liteRtLmCacheCreationLockPath(
            cache.path,
            'model.litertlm',
          );
          final holder = await _holdCreationLock(lockPath);

          Future<void> load() => engine.loadModel(
            modelFile.path,
            modelParams: ModelParams(
              device: ComputeDevice.cpu,
              liteRtLmCacheDir: cache.path,
            ),
          );
          await load();
          const messages = [
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Set mode',
            ),
          ];
          final tools = [
            ToolDefinition(
              name: 'set_mode',
              description: 'Sets mode.',
              parameters: const [],
            ),
          ];
          const params = GenerationParams(maxTokens: 32);
          api.ChatGenerationTask requiredTurn() => engine.createTask(
            messages,
            params: params,
            tools: tools,
            toolChoice: ToolChoice.required,
          );

          const patience = Duration(seconds: 3);
          if (stop == 'subscription') {
            final chunks = <api.LlamaCompletionChunk>[];
            final subscription = engine
                .create(
                  messages,
                  params: params,
                  tools: tools,
                  toolChoice: ToolChoice.required,
                )
                .listen(chunks.add);
            await waitingForLock.future.timeout(patience);
            await subscription.cancel().timeout(patience);
            expect(chunks, isEmpty);
          } else {
            final pending = requiredTurn();
            await waitingForLock.future.timeout(patience);
            switch (stop) {
              case 'engine':
                engine.cancelGeneration();
              case 'task':
                pending.cancel();
              case 'unload':
                await engine.unloadModel().timeout(patience);
              case 'dispose':
                await engine.dispose().timeout(patience);
            }
            final outcome = await pending.done.timeout(patience);
            expect(
              outcome.state,
              api.GenerationTaskState.cancelled,
              reason: '${outcome.error}',
            );
            expect(outcome.error, isNull);
          }
          expect(fake.engineInits, isEmpty);
          expect(fake.probes, isEmpty);

          await holder.release();
          if (stop == 'dispose') {
            final retryHandshake = ReceivePort();
            addTearDown(retryHandshake.close);
            runLiteRtLmWorkerForTesting(
              retryHandshake.sendPort,
              LiteRtLmService(runtimeClientFactory: () => fake),
              exitOnDispose: false,
            );
            engine = createEngine(await retryHandshake.first as SendPort);
            addTearDown(engine.dispose);
          }
          if (stop == 'unload' || stop == 'dispose') await load();
          final retry = await requiredTurn().done.timeout(patience);
          expect(
            retry.state,
            api.GenerationTaskState.completed,
            reason: '${retry.error}',
          );
          expect(fake.engineInits, [(false, null)]);
          expect(fake.sentToolChoices.single, '"required"');
          await (await _holdCreationLock(lockPath)).release();
        },
      );
    }

    for (final (mode, missing, error) in [
      (
        'speculative',
        'speculative decoding drafter',
        StateError('runtime failed'),
      ),
      ('vision', 'image encoder', StateError('runtime failed')),
      ('audio', 'audio encoder', StateError('runtime failed')),
      ('state error', null, StateError('runtime failed')),
      ('argument error', null, ArgumentError('runtime failed')),
      ('unsupported error', null, UnsupportedError('runtime failed')),
    ]) {
      test(
        'required turn reports $mode probe build failure and recovers',
        () async {
          const textMessages = [
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Set mode',
            ),
          ];
          final turn = missing == null
              ? null
              : nonDefaultTurns.singleWhere((turn) => turn.mode == mode);
          final fake = _ToolConstraintRuntimeClient(
            probeSupported: true,
            probeAnswer: true,
          )..initializeError = error;
          final handshake = ReceivePort();
          addTearDown(handshake.close);
          runLiteRtLmWorkerForTesting(
            handshake.sendPort,
            LiteRtLmService(runtimeClientFactory: () => fake),
            exitOnDispose: false,
          );
          final worker = await handshake.first as SendPort;
          final engine = api.LlamaEngine(
            NativeAutoBackend(
              liteRtLmFactory: () => LiteRtLmBackend(initialSendPort: worker),
            ),
          );
          addTearDown(engine.dispose);
          await engine.loadModel(
            (await modelFile.copy('${tempDir.path}/Gemma4-E2B.litertlm')).path,
            modelParams: const ModelParams(device: ComputeDevice.cpu),
          );

          Future<void> requiredTurn(
            List<LlamaChatMessage> messages,
            GenerationParams params,
          ) => engine
              .create(
                messages,
                params: params,
                tools: [
                  ToolDefinition(
                    name: 'set_mode',
                    description: 'Sets mode.',
                    parameters: const [],
                  ),
                ],
                toolChoice: ToolChoice.required,
              )
              .drain<void>();

          const textParams = GenerationParams(maxTokens: 32);
          await expectLater(
            requiredTurn(
              turn?.messages ?? textMessages,
              turn?.params ?? textParams,
            ),
            throwsA(
              missing != null || error is UnsupportedError
                  ? isA<api.LlamaUnsupportedException>().having(
                      (error) => error.message,
                      'message',
                      allOf([
                        startsWith(
                          'Native chat generation is not supported by the active backend: ',
                        ),
                        if (missing != null) contains('declares no $missing'),
                        contains('runtime failed'),
                      ]),
                    )
                  : isA<api.LlamaInferenceException>()
                        .having(
                          (error) => error.message,
                          'message',
                          'Native chat generation failed',
                        )
                        .having(
                          (error) => error.details.runtimeType,
                          'cause',
                          error.runtimeType,
                        ),
            ),
          );
          expect(fake.engineInits, [
            (mode == 'speculative', turn?.visionBackend),
          ]);
          expect(fake.probes, isEmpty);
          expect(fake.sentToolChoices, isEmpty);

          fake.initializeError = null;
          await requiredTurn(textMessages, textParams);
          await requiredTurn(textMessages, textParams);
          expect(fake.engineInits, [
            (mode == 'speculative', turn?.visionBackend),
            (false, null),
          ]);
          expect(fake.sentToolChoices, ['"required"', '"required"']);
        },
      );
    }

    test(
      'required enables constraints only on the seeded conversation',
      () async {
        final fake = _ToolConstraintRuntimeClient(
          probeSupported: true,
          probeAnswer: true,
          rendersMessages: true,
        );
        final service = LiteRtLmService(runtimeClientFactory: () => fake);
        try {
          final modelHandle = await service.loadModel(
            modelFile.path,
            const ModelParams(preferredBackend: GpuBackend.cpu),
          );
          final contextHandle = service.createContext(
            modelHandle,
            const ModelParams(preferredBackend: GpuBackend.cpu),
          );

          expect(
            await service.probeNativeToolCallConstraints(
              tools: [validTool],
              toolChoice: ToolChoice.required,
            ),
            isTrue,
          );
          expect(
            await service.probeNativeToolCallConstraints(
              tools: [validTool],
              toolChoice: ToolChoice.none,
            ),
            isFalse,
          );
          expect(
            await service.probeNativeToolCallConstraints(
              tools: const [],
              toolChoice: ToolChoice.auto,
            ),
            isFalse,
          );
          expect(
            await service.probeNativeToolCallConstraints(
              tools: [
                {'description': 'missing name'},
              ],
              toolChoice: ToolChoice.auto,
            ),
            isFalse,
          );
          expect(fake.probes.length, 1);

          await service
              .generateChat(
                contextHandle,
                const [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: 'Set mode',
                  ),
                ],
                const GenerationParams(maxTokens: 32),
                tools: [validTool],
                toolChoice: ToolChoice.required,
              )
              .drain<void>();
          // First createConversation is the unseeded bundle-template probe.
          expect(fake.conversationConstraints.length, 2);
          expect(fake.conversationConstraints.first, isFalse);
          expect(fake.conversationConstraints.last, isTrue);
          expect(fake.sentToolChoices.last, '"required"');

          final probesBeforeAuto = fake.probes.length;
          await service
              .generateChat(
                contextHandle,
                const [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: 'Auto mode',
                  ),
                ],
                const GenerationParams(maxTokens: 32),
                tools: [validTool],
                toolChoice: ToolChoice.auto,
              )
              .drain<void>();
          expect(fake.probes.length, probesBeforeAuto);
          expect(fake.conversationConstraints.last, isFalse);
          expect(fake.sentToolChoices.last, isNull);

          final probesBeforeNone = fake.probes.length;
          await service
              .generateChat(
                contextHandle,
                const [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: 'No tools',
                  ),
                ],
                const GenerationParams(maxTokens: 32),
                tools: [validTool],
                toolChoice: ToolChoice.none,
              )
              .drain<void>();
          expect(fake.probes.length, probesBeforeNone);
          expect(fake.conversationConstraints.last, isFalse);
          expect(fake.sentToolChoices.last, isNull);

          // Malformed tool never reaches native probe.
          final probesBeforeMalformed = fake.probes.length;
          await expectLater(
            service
                .generateChat(
                  contextHandle,
                  const [
                    LlamaChatMessage.fromText(
                      role: LlamaChatRole.user,
                      text: 'Bad tool',
                    ),
                  ],
                  const GenerationParams(maxTokens: 32),
                  tools: [
                    {'description': 'no name'},
                  ],
                  toolChoice: ToolChoice.required,
                )
                .drain<void>(),
            throwsA(isA<UnsupportedError>()),
          );
          expect(fake.probes.length, probesBeforeMalformed);
        } finally {
          service.dispose();
        }
      },
    );

    for (final vision in [false, true]) {
      test(
        'probe reuses the engine with ${vision ? 'vision' : 'speculation'}',
        () async {
          final fake = _ToolConstraintRuntimeClient(
            probeSupported: true,
            probeAnswer: true,
          );
          final service = LiteRtLmService(runtimeClientFactory: () => fake);
          addTearDown(service.dispose);
          const modelParams = ModelParams(device: ComputeDevice.cpu);
          final modelHandle = await service.loadModel(
            modelFile.path,
            modelParams,
          );
          final context = service.createContext(modelHandle, modelParams);
          final messages = [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                const LlamaTextContent('Set mode'),
                if (vision)
                  LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
              ],
            ),
          ];
          Future<void> generate() => service
              .generateChat(
                context,
                messages,
                GenerationParams(maxTokens: 32, speculativeDecoding: !vision),
                tools: [validTool],
              )
              .drain<void>();

          await generate();
          expect(
            await service.probeNativeToolCallConstraints(
              tools: [validTool],
              toolChoice: ToolChoice.required,
            ),
            isTrue,
          );
          await generate();

          expect(fake.engineInits, [(!vision, vision ? 'cpu' : null)]);
        },
      );
    }

    for (final failure in [
      'none',
      'build',
      'unload',
      'lock',
      'settings',
      'cancel',
    ]) {
      test(
        'probes the supported processor after $failure before a settings change',
        () async {
          final fake = _ToolConstraintRuntimeClient(
            probeSupported: true,
            probeAnswer: true,
          );
          var timeOutLock = false;
          final service = LiteRtLmService(
            runtimeClientFactory: () => fake,
            cacheCreationLocker: (path, {required throwIfCancelled}) async {
              if (timeOutLock) throw TimeoutException('cache lock wait');
              return acquireModelCacheEntryLock(
                path,
                throwIfCancelled: throwIfCancelled,
              );
            },
          );
          addTearDown(service.dispose);
          const loadParams = ModelParams(device: ComputeDevice.cpu);
          var model = await service.loadModel(modelFile.path, loadParams);
          var context = service.createContext(model, loadParams);
          const messages = [
            LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: 'Set mode',
            ),
          ];
          const plain = GenerationParams(maxTokens: 32);
          const speculative = GenerationParams(
            maxTokens: 32,
            speculativeDecoding: true,
          );
          Future<void> warm() =>
              service.generateChat(context, messages, plain).drain<void>();
          Future<bool> probe(GenerationParams params) =>
              service.probeNativeToolCallConstraints(
                tools: [validTool],
                toolChoice: ToolChoice.required,
                turn: (params: params, maxNumImages: null, enableAudio: false),
              );

          await warm();
          if (failure != 'none') {
            timeOutLock = failure == 'lock';
            fake.initializeError = switch (failure) {
              'build' ||
              'unload' ||
              'cancel' => LiteRtLmEngineCreateError('build failure'),
              'settings' => LiteRtLmEngineSettingsException(
                'invalid engine settings',
              ),
              _ => null,
            };
            if (failure == 'cancel') {
              final started = Completer<void>();
              final finish = Completer<void>();
              fake.beforeInitialize = () {
                started.complete();
                return finish.future;
              };
              final error = expectLater(probe(speculative), throwsA(anything));
              await started.future;
              service.cancelToolConstraintProbe();
              finish.complete();
              await error;
              fake.beforeInitialize = null;
            } else {
              await expectLater(probe(speculative), throwsA(anything));
            }
            expect(fake.probes, hasLength(1));
            fake.initializeError = null;
            timeOutLock = false;
            if (failure == 'unload') {
              service.freeContext(context);
              service.freeModel(model);
              model = await service.loadModel(modelFile.path, loadParams);
              context = service.createContext(model, loadParams);
            }
            await warm();
          }

          final buildsBefore = fake.engineInits.length;
          final probesBefore = fake.probes.length;
          expect(await probe(speculative), isTrue);
          expect(fake.engineInits, hasLength(buildsBefore + 1));
          expect(fake.probes, hasLength(probesBefore + 2));
          expect(await probe(plain), isTrue);
          expect(fake.engineInits, hasLength(buildsBefore + 2));
          expect(fake.probes, hasLength(probesBefore + 4));
        },
      );
    }

    test('a rejected probe does not cache a model-wide refusal', () async {
      final fake = _ToolConstraintRuntimeClient(
        probeSupported: true,
        probeAnswer: false,
      );
      final service = LiteRtLmService(runtimeClientFactory: () => fake);
      addTearDown(service.dispose);
      const loadParams = ModelParams(device: ComputeDevice.cpu);
      final model = await service.loadModel(modelFile.path, loadParams);
      final context = service.createContext(model, loadParams);
      const messages = [
        LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Set mode'),
      ];
      const params = GenerationParams(maxTokens: 32);
      await service.generateChat(context, messages, params).drain<void>();
      Future<bool> probe(
        List<Map<String, dynamic>> tools,
        GenerationParams params,
      ) => service.probeNativeToolCallConstraints(
        tools: tools,
        toolChoice: ToolChoice.required,
        turn: (params: params, maxNumImages: null, enableAudio: false),
      );

      const speculative = GenerationParams(
        maxTokens: 32,
        speculativeDecoding: true,
      );
      await expectLater(
        probe([
          {'name': 'rejected_tool'},
        ], speculative),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(fake.engineInits, [(false, null)]);
      expect(fake.probes, hasLength(1));

      fake.probeAnswer = true;
      expect(await probe([validTool], speculative), isTrue);
      expect(await probe([validTool], params), isTrue);
      expect(fake.engineInits, [(false, null), (true, null), (false, null)]);
      expect(fake.probes, hasLength(5));
    });

    test('probe false keeps auto unconstrained and rejects required', () async {
      final fake = _ToolConstraintRuntimeClient(
        probeSupported: true,
        probeAnswer: false,
      );
      final service = LiteRtLmService(runtimeClientFactory: () => fake);
      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );

        await service
            .generateChat(
              contextHandle,
              const [
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text: 'Auto mode',
                ),
              ],
              const GenerationParams(maxTokens: 32),
              tools: [validTool],
              toolChoice: ToolChoice.auto,
            )
            .drain<void>();
        expect(fake.conversationConstraints.last, isFalse);
        expect(fake.sentToolChoices.last, isNull);

        await expectLater(
          service
              .generateChat(
                contextHandle,
                const [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: 'Required mode',
                  ),
                ],
                const GenerationParams(maxTokens: 32),
                tools: [validTool],
                toolChoice: ToolChoice.required,
              )
              .drain<void>(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('rejected the tool definitions'),
            ),
          ),
        );
      } finally {
        service.dispose();
      }
    });
  });

  test(
    'rejects native required tool choice before runtime initialization',
    () async {
      final fakeClient = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => fakeClient);

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(preferredBackend: GpuBackend.cpu),
        );

        await expectLater(
          service
              .generateChat(
                contextHandle,
                const [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: 'Call get_weather for Seoul.',
                  ),
                ],
                const GenerationParams(maxTokens: 32),
                tools: [
                  ToolDefinition(
                    name: 'get_weather',
                    description: 'Gets weather.',
                    parameters: const [],
                    handler: (_) async => 'sunny',
                  ).toJson(),
                ],
                toolChoice: ToolChoice.required,
              )
              .drain<void>(),
          throwsA(
            isA<UnsupportedError>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('ToolChoice.required enforcement'),
                contains('ToolChoice.auto'),
                contains('grammar-capable backend'),
              ),
            ),
          ),
        );
        expect(fakeClient.initializeStarted.isCompleted, isFalse);
        expect(fakeClient.createConversationCount, 0);
        expect(fakeClient.generateCount, 0);
      } finally {
        service.dispose();
      }
    },
  );

  test(
    'recreates LiteRT-LM client when speculative decoding changes',
    () async {
      final firstClient = _FakeLiteRtLmRuntimeClient();
      final secondClient = _FakeLiteRtLmRuntimeClient();
      final clients = <_FakeLiteRtLmRuntimeClient>[firstClient, secondClient];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
      );

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );

        final firstChunks = service
            .generate(
              contextHandle,
              'hello',
              const GenerationParams(maxTokens: 7, speculativeDecoding: true),
            )
            .toList();
        await firstClient.generateStarted.future;
        firstClient.generated.add('first');
        await firstClient.generated.close();
        await firstChunks;

        final secondChunks = service
            .generate(
              contextHandle,
              'hello',
              const GenerationParams(maxTokens: 7),
            )
            .toList();
        await secondClient.generateStarted.future;
        secondClient.generated.add('second');
        await secondClient.generated.close();
        await secondChunks;

        expect(firstClient.lastSpeculativeDecoding, isTrue);
        expect(firstClient.disposeCount, 1);
        expect(secondClient.lastSpeculativeDecoding, isFalse);
        expect(nextClient, 2);
      } finally {
        service.dispose();
      }
    },
  );

  test('changes response limits without recreating the client', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    var clientCreations = 0;
    final service = LiteRtLmService(
      clientFactory: () {
        clientCreations++;
        return fakeClient;
      },
    );

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      final first = service
          .generate(
            contextHandle,
            'short',
            const GenerationParams(maxTokens: 2),
          )
          .toList();
      await fakeClient.generateStarted.future;
      fakeClient.generated.add('one');
      await fakeClient.generated.close();
      await first;

      fakeClient.resetGenerated();
      final second = service
          .generate(
            contextHandle,
            'long allowance',
            const GenerationParams(maxTokens: 1024),
          )
          .toList();
      await Future<void>.delayed(Duration.zero);
      fakeClient.generated.add('two');
      await fakeClient.generated.close();
      await second;

      expect(clientCreations, 1);
      expect(fakeClient.lastOutputTokens, 256);
      expect(fakeClient.lastMaxOutputTokens, 1024);
    } finally {
      service.dispose();
    }
  });

  test(
    'recreates LiteRT-LM client when audio media needs an executor',
    () async {
      final firstClient = _FakeLiteRtLmRuntimeClient();
      final secondClient = _FakeLiteRtLmRuntimeClient();
      final clients = <_FakeLiteRtLmRuntimeClient>[firstClient, secondClient];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
      );

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );

        final firstChunks = service
            .generate(
              contextHandle,
              'hello',
              const GenerationParams(maxTokens: 7),
            )
            .toList();
        await firstClient.generateStarted.future;
        firstClient.generated.add('first');
        await firstClient.generated.close();
        await firstChunks;

        final secondChunks = service.generateChat(contextHandle, [
          LlamaChatMessage.withContent(
            role: LlamaChatRole.user,
            content: [
              const LlamaTextContent('Transcribe this.'),
              LlamaAudioContent(
                bytes: Uint8List.fromList(const <int>[1, 2, 3]),
              ),
            ],
          ),
        ], const GenerationParams(maxTokens: 7)).toList();
        await secondClient.generateStarted.future;
        secondClient.generated.add('second');
        await secondClient.generated.close();
        await secondChunks;

        expect(firstClient.disposeCount, 1);
        expect(secondClient.lastVisionBackend, isNull);
        expect(secondClient.lastAudioBackend, 'cpu');
        expect(secondClient.lastMaxNumImages, isNull);
        expect(secondClient.lastVisualTokenBudget, isNull);
        expect(nextClient, 2);
      } finally {
        service.dispose();
      }
    },
  );

  test('buffers stop-sequence tails when no stop is found', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      final chunks = <List<int>>[];
      final subscription = service
          .generate(
            contextHandle,
            'hello',
            const GenerationParams(stopSequences: ['XYZ']),
          )
          .listen(chunks.add);

      await fakeClient.generateStarted.future;
      fakeClient.generated
        ..add('ab')
        ..add('cd')
        ..add('ef');
      unawaited(fakeClient.generated.close());
      await subscription.asFuture<void>();

      expect(utf8.decode(chunks.expand((chunk) => chunk).toList()), 'abcdef');
      expect(fakeClient.cancelCount, 0);
    } finally {
      service.dispose();
    }
  });

  test('skips empty chunks when no stop sequences are configured', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      final chunks = <List<int>>[];
      final subscription = service
          .generate(contextHandle, 'hello', const GenerationParams())
          .listen(chunks.add);

      await fakeClient.generateStarted.future;
      fakeClient.generated
        ..add('')
        ..add('visible');
      unawaited(fakeClient.generated.close());
      await subscription.asFuture<void>();

      expect(chunks, hasLength(1));
      expect(utf8.decode(chunks.single), 'visible');
    } finally {
      service.dispose();
    }
  });

  for (final nativeChat in [false, true]) {
    for (final failure in [
      'handle',
      'media',
      'params',
      'setup',
      'initialize',
    ]) {
      test('admitted LiteRT request clears previous metrics '
          '(chat: $nativeChat, exit: $failure)', () async {
        final firstClient = _FakeLiteRtLmRuntimeClient();
        final nextClient = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
        var clients = 0;
        final service = LiteRtLmService(
          clientFactory: () => clients++ == 0 ? firstClient : nextClient,
        );
        addTearDown(service.dispose);
        final model = await service.loadModel(
          modelFile.path,
          const ModelParams(),
        );
        final context = service.createContext(model, const ModelParams());
        final first = service
            .generate(context, 'first', const GenerationParams())
            .drain<void>();
        await firstClient.generateStarted.future;
        await firstClient.generated.close();
        await first;
        expect(service.getPerformanceContext(context), isNotNull);
        if (failure == 'setup') {
          firstClient.onCreateConversation = service.cancelGeneration;
        }
        final params = failure == 'params'
            ? const GenerationParams(grammar: 'invalid')
            : GenerationParams(speculativeDecoding: failure == 'initialize');
        final handle = failure == 'handle' ? -1 : context;
        final stream = nativeChat
            ? service.generateChat(
                handle,
                failure == 'media'
                    ? [
                        LlamaChatMessage.withContent(
                          role: LlamaChatRole.user,
                          content: [LlamaVideoContent(bytes: Uint8List(1))],
                        ),
                      ]
                    : [
                        LlamaChatMessage.fromText(
                          role: LlamaChatRole.user,
                          text: 'next',
                        ),
                      ],
                params,
              )
            : service.generate(
                handle,
                'next',
                params,
                parts: failure == 'media'
                    ? [LlamaImageContent(bytes: Uint8List(1))]
                    : null,
              );
        final done =
            failure == 'handle' || failure == 'media' || failure == 'params'
            ? expectLater(
                stream,
                emitsError(
                  failure == 'handle'
                      ? isA<StateError>()
                      : isA<UnsupportedError>(),
                ),
              )
            : expectLater(stream, emitsDone);
        if (failure == 'initialize') {
          await nextClient.initializeStarted.future;
          service.cancelGeneration();
          nextClient.completeInitialize();
        }
        await done;
        expect(service.getPerformanceContext(context), isNull);
        expect(firstClient.generateCount, 1);
        expect(nextClient.generateCount, 0);
      });
    }
  }

  test('stores LiteRT-LM runtime metrics as performance context', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient()
      ..metrics = const LiteRtLmRuntimeMetrics(
        inputTokens: 8,
        outputTokens: 5,
        timeToFirstTokenSeconds: 0.05,
        initSeconds: 0.25,
        prefillTokensPerSecond: 40,
        decodeTokensPerSecond: 25,
        wallMilliseconds: 123,
      );
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      final subscription = service
          .generate(contextHandle, 'hello', const GenerationParams())
          .listen((_) {});

      await fakeClient.generateStarted.future;
      fakeClient.generated.add('done');
      unawaited(fakeClient.generated.close());
      await subscription.asFuture<void>();

      final perf = service.getPerformanceContext(contextHandle);
      expect(perf, isNotNull);
      expect(perf!.loadMs, 250);
      expect(perf.promptEvalMs, 200);
      expect(perf.evalMs, 200);
      expect(perf.promptEvalTokens, 8);
      expect(perf.evalTokens, 5);
      expect(perf.sampleCount, 5);
    } finally {
      service.dispose();
    }
  });

  test('clears performance context when runtime metrics fail', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient()
      ..metricsError = StateError('metrics unavailable');
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      final subscription = service
          .generate(contextHandle, 'hello', const GenerationParams())
          .listen((_) {});

      await fakeClient.generateStarted.future;
      fakeClient.generated.add('done');
      unawaited(fakeClient.generated.close());
      await subscription.asFuture<void>();

      expect(service.getPerformanceContext(contextHandle), isNull);
    } finally {
      service.dispose();
    }
  });

  test(
    'cancels when cancellation is requested after conversation setup',
    () async {
      final fakeClient = _FakeLiteRtLmRuntimeClient();
      final service = LiteRtLmService(clientFactory: () => fakeClient);
      fakeClient.onCreateConversation = service.cancelGeneration;

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );

        final chunks = await service
            .generate(contextHandle, 'hello', const GenerationParams())
            .toList();

        expect(chunks, isEmpty);
        expect(fakeClient.createConversationCount, 1);
        expect(fakeClient.generateCount, 0);
        expect(fakeClient.cancelCount, 2);
      } finally {
        service.dispose();
      }
    },
  );

  test('maxTokens less than one is a no-op and clears metrics', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(contextSize: 3072, preferredBackend: GpuBackend.cpu),
      );

      final firstSubscription = service
          .generate(
            contextHandle,
            'hello',
            const GenerationParams(maxTokens: 2, stopSequences: ['STOP']),
          )
          .listen((_) {});

      await fakeClient.generateStarted.future;
      fakeClient.generated.add('alpha STOP hidden');
      await fakeClient.generated.close();
      await firstSubscription.asFuture<void>();

      expect(service.getPerformanceContext(contextHandle), isNotNull);
      expect(fakeClient.lastOutputTokens, 256);
      expect(fakeClient.createConversationCount, 1);
      expect(fakeClient.generateCount, 1);

      final zeroChunks = await service
          .generate(
            contextHandle,
            'should not run',
            const GenerationParams(maxTokens: 0),
          )
          .toList();
      final negativeChunks = await service
          .generate(
            contextHandle,
            'should not run either',
            const GenerationParams(maxTokens: -1),
          )
          .toList();

      expect(zeroChunks, isEmpty);
      expect(negativeChunks, isEmpty);
      expect(service.getPerformanceContext(contextHandle), isNull);
      expect(fakeClient.lastOutputTokens, 256);
      expect(fakeClient.createConversationCount, 1);
      expect(fakeClient.generateCount, 1);
    } finally {
      service.dispose();
    }
  });

  test(
    'freeContext disposes runtime client and clears context metrics',
    () async {
      final firstClient = _FakeLiteRtLmRuntimeClient();
      final secondClient = _FakeLiteRtLmRuntimeClient()
        ..tokenizeResult = const <int>[42];
      final clients = <_FakeLiteRtLmRuntimeClient>[firstClient, secondClient];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
      );

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );
        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );

        final subscription = service
            .generate(
              contextHandle,
              'hello',
              const GenerationParams(stopSequences: ['STOP']),
            )
            .listen((_) {});
        await firstClient.generateStarted.future;
        firstClient.generated.add('done STOP hidden');
        await subscription.asFuture<void>();

        expect(service.getPerformanceContext(contextHandle), isNotNull);

        service.freeContext(contextHandle);
        expect(firstClient.disposeCount, 1);

        final nextContextHandle = service.createContext(
          modelHandle,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );
        expect(nextContextHandle, isNot(contextHandle));
        expect(service.getPerformanceContext(nextContextHandle), isNull);
        expect(await service.tokenize(modelHandle, 'after-free', true), [42]);
        expect(secondClient.lastTokenizeText, 'after-free');
        expect(nextClient, 2);
      } finally {
        service.dispose();
      }
    },
  );

  test(
    'createContext disposes pre-context runtime client and applies params',
    () async {
      final firstClient = _FakeLiteRtLmRuntimeClient()
        ..tokenizeResult = const <int>[1];
      final secondClient = _FakeLiteRtLmRuntimeClient()
        ..tokenizeResult = const <int>[2];
      final clients = <_FakeLiteRtLmRuntimeClient>[firstClient, secondClient];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
      );

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(
            contextSize: 2048,
            preferredBackend: GpuBackend.cpu,
          ),
        );

        expect(await service.tokenize(modelHandle, 'before-context', true), [
          1,
        ]);
        expect(firstClient.lastMaxTokens, 2048);

        final contextHandle = service.createContext(
          modelHandle,
          const ModelParams(
            contextSize: 4096,
            preferredBackend: GpuBackend.cpu,
          ),
        );

        expect(firstClient.disposeCount, 1);
        expect(service.getContextSize(contextHandle), 4096);
        expect(await service.tokenize(modelHandle, 'after-context', true), [2]);
        expect(secondClient.lastTokenizeText, 'after-context');
        expect(secondClient.lastMaxTokens, 4096);
        expect(nextClient, 2);
      } finally {
        service.dispose();
      }
    },
  );

  test(
    'recreating context disposes previous runtime client and metrics',
    () async {
      final firstClient = _FakeLiteRtLmRuntimeClient();
      final secondClient = _FakeLiteRtLmRuntimeClient()
        ..tokenizeResult = const <int>[7];
      final clients = <_FakeLiteRtLmRuntimeClient>[firstClient, secondClient];
      var nextClient = 0;
      final service = LiteRtLmService(
        clientFactory: () => clients[nextClient++],
      );

      try {
        final modelHandle = await service.loadModel(
          modelFile.path,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );
        final firstContextHandle = service.createContext(
          modelHandle,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );

        final subscription = service
            .generate(
              firstContextHandle,
              'hello',
              const GenerationParams(stopSequences: ['STOP']),
            )
            .listen((_) {});
        await firstClient.generateStarted.future;
        firstClient.generated.add('done STOP hidden');
        await subscription.asFuture<void>();

        expect(service.getPerformanceContext(firstContextHandle), isNotNull);

        final secondContextHandle = service.createContext(
          modelHandle,
          const ModelParams(
            contextSize: 3072,
            preferredBackend: GpuBackend.cpu,
          ),
        );

        expect(secondContextHandle, isNot(firstContextHandle));
        expect(firstClient.disposeCount, 1);
        expect(
          () => service.getPerformanceContext(firstContextHandle),
          throwsStateError,
        );
        expect(service.getPerformanceContext(secondContextHandle), isNull);
        expect(await service.tokenize(modelHandle, 'after-recreate', true), [
          7,
        ]);
        expect(secondClient.lastTokenizeText, 'after-recreate');
        expect(nextClient, 2);
      } finally {
        service.dispose();
      }
    },
  );

  group('generation controls', () {
    late _FakeLiteRtLmRuntimeClient client;
    late ({String name, bool? isReasoning})? firstChannel;
    late LiteRtLmService service;
    late int context;

    setUp(() async {
      client = _FakeLiteRtLmRuntimeClient();
      firstChannel = (name: 'thought', isReasoning: null);
      service = LiteRtLmService(
        clientFactory: () => client,
        readBundleFirstChannel: (_) => firstChannel,
      );
      final model = await service.loadModel(
        modelFile.path,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu),
      );
      context = service.createContext(model, const ModelParams());
    });

    tearDown(() => service.dispose());

    Future<void> answer() async {
      await client.generateStarted.future;
      client.generated.add('A');
      await client.generated.close();
    }

    Future<void> raw(GenerationParams params) async {
      final done = service.generate(context, 'Hello', params).drain<void>();
      await answer();
      await done;
    }

    Future<void> chat(GenerationParams params, {bool enableThinking = true}) {
      final done = service
          .generateChat(
            context,
            const [
              LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
            ],
            params,
            enableThinking: enableThinking,
          )
          .drain<void>();
      return answer().then((_) => done);
    }

    for (final (params, name) in [
      (const GenerationParams(penalty: 1.3), 'penalty'),
      (
        const GenerationParams(
          thinkingBudget: api.ThinkingBudget(maxTokens: 4),
        ),
        'thinking budget',
      ),
    ]) {
      test(
        'retries the $name probe on the same model after a runtime load failure',
        () async {
          var runtimeAvailable = false;
          final runtime = LiteRtLmService(
            runtimeClientFactory: () => runtimeAvailable
                ? LiteRtLmLegacyServiceClient(client)
                : createLiteRtLmSelectedServiceClient(
                    abi: Abi.macosArm64,
                    allowV1: false,
                    openLibrary: (_) => throw ArgumentError(
                      "Failed to load dynamic library 'libCLiteRTLM_mac.dylib': "
                      "tried: 'libCLiteRTLM_mac.dylib' (no such file).",
                    ),
                  ),
            readBundleFirstChannel: (_) => firstChannel,
            useTempCacheDir: false,
          );
          addTearDown(runtime.dispose);
          const modelParams = LiteRtLmModelParams(device: ComputeDevice.cpu);
          final model = await runtime.loadModel(modelFile.path, modelParams);
          final context = runtime.createContext(model, modelParams);
          Stream<List<int>> generate() => params.thinkingBudget == null
              ? runtime.generate(context, 'Hi', params)
              : runtime.generateChat(context, const [
                  LlamaChatMessage.fromText(
                    role: LlamaChatRole.user,
                    text: 'Hi',
                  ),
                ], params);
          await expectLater(
            generate().drain<void>(),
            throwsA(isA<LlamaBackendInitializationException>()),
          );
          runtimeAvailable = true;
          final output = generate().toList();
          await Future.wait<void>([answer(), output], eagerError: true);
          expect(await output, [utf8.encode('A')]);
        },
      );
    }

    test('leaves the default penalty unapplied', () async {
      await raw(const GenerationParams(maxTokens: 8));

      expect(client.lastRepetitionPenalty, isNull);
      expect(client.lastPresencePenalty, isNull);
      expect(client.lastThinkingTokenBudget, isNull);
    });

    test('passes non-default penalties to raw generation', () async {
      await raw(const GenerationParams(penalty: 1.3, presencePenalty: -0.4));

      expect(client.lastRepetitionPenalty, 1.3);
      expect(client.lastPresencePenalty, -0.4);
    });

    test('passes only the penalty that differs from its default', () async {
      await chat(const GenerationParams(presencePenalty: 0.6));

      expect(client.lastRepetitionPenalty, isNull);
      expect(client.lastPresencePenalty, 0.6);
    });

    test('passes a thinking budget to native chat generation', () async {
      await chat(
        const GenerationParams(
          penalty: 1.2,
          thinkingBudget: ThinkingBudget(
            maxTokens: 32,
            startTag: '<think>',
            endTag: '</think>',
          ),
        ),
      );

      expect(client.lastThinkingTokenBudget, 32);
      expect(client.lastRepetitionPenalty, 1.2);
    });

    test('sends no budget when thinking is disabled', () async {
      await chat(
        const GenerationParams(thinkingBudget: ThinkingBudget(maxTokens: 32)),
        enableThinking: false,
      );

      expect(client.lastThinkingTokenBudget, isNull);
    });

    test('accepts a first channel flagged as reasoning', () async {
      firstChannel = (name: 'analysis', isReasoning: true);

      await chat(
        const GenerationParams(thinkingBudget: ThinkingBudget(maxTokens: 4)),
      );

      expect(client.lastThinkingTokenBudget, 4);
    });

    test('reports the controls the runtime and bundle apply', () {
      expect(service.generationControls(), (
        penalties: true,
        thinkingBudget: true,
      ));
    });

    test('reports no thinking budget for a bundle without a thinking '
        'channel', () async {
      firstChannel = (name: 'tool', isReasoning: null);
      final other = LiteRtLmService(
        clientFactory: () => client,
        readBundleFirstChannel: (_) => firstChannel,
      );
      addTearDown(other.dispose);

      expect(other.generationControls().thinkingBudget, isFalse);
      await other.loadModel(modelFile.path, const ModelParams());
      expect(other.generationControls(), (
        penalties: true,
        thinkingBudget: false,
      ));
    });

    test('rereads the thinking channel when another bundle loads', () async {
      expect(service.generationControls().thinkingBudget, isTrue);

      firstChannel = null;
      final model = await service.loadModel(
        modelFile.path,
        const ModelParams(liteRtLmBackend: LiteRtLmBackendPreference.cpu),
      );
      final reloaded = service.createContext(model, const ModelParams());

      expect(service.generationControls(), (
        penalties: true,
        thinkingBudget: false,
      ));
      await expectLater(
        service.generateChat(
          reloaded,
          const [
            LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
          ],
          const GenerationParams(thinkingBudget: ThinkingBudget(maxTokens: 8)),
        ),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('declares no thinking channel'),
          ),
        ),
      );
      expect(client.generateCount, 0);
    });

    test('reports no controls for a runtime without their APIs', () {
      client
        ..samplingPenalties = false
        ..thinkingBudget = false;

      expect(service.generationControls(), (
        penalties: false,
        thinkingBudget: false,
      ));
    });

    Matcher unsupported(String fragment) => emitsError(
      isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        contains(fragment),
      ),
    );

    for (final (name, params, fragment) in [
      (
        'a penalty below 1.0',
        const GenerationParams(penalty: 0.9),
        'start at 1.0',
      ),
      (
        'penalties with speculative decoding',
        const GenerationParams(presencePenalty: 0.5, speculativeDecoding: true),
        'speculative decoding',
      ),
      (
        'a thinking budget with speculative decoding',
        const GenerationParams(
          thinkingBudget: ThinkingBudget(maxTokens: 8),
          speculativeDecodingConfig: SpeculativeDecodingConfig.mtp(),
        ),
        'speculative decoding',
      ),
      (
        'a forced thinking message',
        const GenerationParams(
          thinkingBudget: ThinkingBudget(maxTokens: 8, forcedMessage: 'Done.'),
        ),
        'forcedMessage',
      ),
      (
        'a zero thinking budget',
        const GenerationParams(thinkingBudget: ThinkingBudget(maxTokens: 0)),
        'zero thinking token budget as no budget',
      ),
    ]) {
      test('refuses $name before sending', () async {
        await expectLater(
          service.generateChat(context, const [
            LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
          ], params),
          unsupported(fragment),
        );
        expect(client.generateCount, 0);
      });
    }

    test('refuses penalties on a runtime without the penalty API', () async {
      client.samplingPenalties = false;

      await expectLater(
        service.generate(context, 'Hi', const GenerationParams(penalty: 1.0)),
        unsupported('does not export the repetition penalty API'),
      );
      expect(client.generateCount, 0);
    });

    test('refuses a thinking budget on a runtime without the thinking '
        'API', () async {
      client.thinkingBudget = false;

      await expectLater(
        service.generateChat(
          context,
          const [
            LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
          ],
          const GenerationParams(thinkingBudget: ThinkingBudget(maxTokens: 8)),
        ),
        unsupported('does not export the thinking config API'),
      );
      expect(client.generateCount, 0);
    });

    for (final channel in <({String name, bool? isReasoning})?>[
      null,
      (name: 'tool', isReasoning: null),
      (name: 'thought', isReasoning: false),
    ]) {
      test('refuses a thinking budget when the first channel is '
          '$channel', () async {
        firstChannel = channel;

        await expectLater(
          service.generateChat(
            context,
            const [
              LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hi'),
            ],
            const GenerationParams(
              thinkingBudget: ThinkingBudget(maxTokens: 8),
            ),
          ),
          unsupported('declares no thinking channel'),
        );
        expect(client.generateCount, 0);
      });
    }

    test('rejects non-finite penalties', () async {
      await expectLater(
        service.generate(
          context,
          'Hi',
          const GenerationParams(presencePenalty: double.nan),
        ),
        emitsError(isArgumentError),
      );
      expect(client.generateCount, 0);
    });
  });

  test('rejects unsupported LiteRT-LM generation params', () async {
    final service = LiteRtLmService();

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(minP: 0.1),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            contains('minP'),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(topLogprobs: 0),
        ),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(contains('LiteRT-LM'), contains('topLogprobs')),
          ),
        ),
      );

      for (final (option, params) in const [
        ('contextShift', GenerationParams(contextShift: ContextShift())),
        ('frequencyPenalty', GenerationParams(frequencyPenalty: 1)),
        ('penaltyLastN', GenerationParams(penaltyLastN: 0)),
        ('logitBias', GenerationParams(logitBias: {3: 1})),
        ('typicalP', GenerationParams(typicalP: 0.5)),
        ('topNSigma', GenerationParams(topNSigma: 1)),
        ('xtc', GenerationParams(xtcProbability: 0.5)),
        ('xtc', GenerationParams(xtcThreshold: 0.2)),
        ('dynamicTemperature', GenerationParams(dynatempRange: 0.5)),
        ('dynamicTemperature', GenerationParams(dynatempExponent: 2)),
        ('mirostat', GenerationParams(mirostat: 1)),
        ('mirostat', GenerationParams(mirostatTau: 4)),
        ('mirostat', GenerationParams(mirostatEta: 0.2)),
        ('adaptiveP', GenerationParams(adaptiveTarget: 0.5)),
        ('dry', GenerationParams(dryMultiplier: 0.8)),
      ]) {
        await expectLater(
          service.generate(contextHandle, 'hello', params),
          emitsError(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(contains('LiteRT-LM'), contains(option)),
            ),
          ),
        );
      }

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(ignoreEos: true),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            contains('ignoreEos'),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(
            speculativeDecodingConfig: SpeculativeDecodingConfig.draftDspark(
              draftModelPath: 'draft.gguf',
            ),
          ),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            allOf(
              contains('speculativeDecodingConfig.strategy'),
              contains('speculativeDecodingConfig.draftModel'),
              isNot(contains('draftModelPath')),
            ),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(thinkingBudget: ThinkingBudget(maxTokens: 16)),
        ),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('raw prompt generation has no thinking budget'),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(
            grammarLazy: true,
            grammarTriggers: [
              GenerationGrammarTrigger.typed(
                type: GrammarTriggerType.word,
                value: '<tool_call>',
              ),
            ],
            preservedTokens: ['<tool_call>'],
            grammarRoot: 'tool_call',
          ),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            allOf(
              contains('GenerationParams: grammarLazy,'),
              contains('grammarLazy'),
              contains('grammarTriggers'),
              contains('preservedTokens'),
              contains('grammarRoot'),
            ),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(
            speculativeDecodingConfig: SpeculativeDecodingConfig.mtp(
              draftTokenMax: 3,
              draftModelPath: 'draft.gguf',
              draftMicroBatchSize: 8,
            ),
          ),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            allOf(
              contains('speculativeDecodingConfig.draftTokenMax'),
              contains('speculativeDecodingConfig.draftMicroBatchSize'),
              contains('speculativeDecodingConfig.draftModel'),
              isNot(contains('draftModelPath')),
            ),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(
            speculativeDecodingConfig: SpeculativeDecodingConfig.ngramSimple(
              draftTokenMax: 4,
              ngramSize: 12,
              ngramSizeM: 16,
              ngramMinHits: 2,
            ),
          ),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            allOf(
              contains('speculativeDecodingConfig.strategy'),
              contains('speculativeDecodingConfig.draftTokenMax'),
              contains('speculativeDecodingConfig.ngramSize'),
              contains('speculativeDecodingConfig.ngramSizeN'),
              contains('speculativeDecodingConfig.ngramSizeM'),
              contains('speculativeDecodingConfig.ngramMinHits'),
            ),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(
            speculativeDecodingConfig: SpeculativeDecodingConfig.mtp(
              draftSplitProbability: 0.1,
            ),
          ),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            contains('speculativeDecodingConfig.draftSplitProbability'),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(
            speculativeDecodingConfig: SpeculativeDecodingConfig.mixed(
              strategies: [
                SpeculativeDecodingStrategy.ngramMod,
                SpeculativeDecodingStrategy.mtp,
              ],
              ngramMatch: 2,
              ngramTokenMin: 1,
              ngramTokenMax: 4,
            ),
          ),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            allOf(
              contains('speculativeDecodingConfig.strategy'),
              contains('speculativeDecodingConfig.ngramMatch'),
              contains('speculativeDecodingConfig.ngramTokenMin'),
              contains('speculativeDecodingConfig.ngramTokenMax'),
            ),
          ),
        ),
      );

      await expectLater(
        service.generate(
          contextHandle,
          'hello',
          const GenerationParams(
            speculativeDecodingConfig: SpeculativeDecodingConfig.ngramCache(
              ngramCacheStaticPath: 'static.ngram',
              ngramCacheDynamicPath: 'dynamic.ngram',
            ),
          ),
        ),
        emitsError(
          isA<UnsupportedError>().having(
            (error) => error.message.toString(),
            'message',
            allOf(
              contains('speculativeDecodingConfig.strategy'),
              contains('speculativeDecodingConfig.ngramCacheStaticPath'),
              contains('speculativeDecodingConfig.ngramCacheDynamicPath'),
            ),
          ),
        ),
      );
    } finally {
      service.dispose();
    }
  });

  test('latches cancellation while LiteRT-LM client initializes', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient(blockInitialize: true);
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(),
      );

      final chunks = <List<int>>[];
      final subscription = service
          .generate(contextHandle, 'hello', const GenerationParams())
          .listen(chunks.add);

      await fakeClient.initializeStarted.future;
      service.cancelGeneration();
      fakeClient.completeInitialize();
      await subscription.asFuture<void>();

      expect(chunks, isEmpty);
      expect(fakeClient.createConversationCount, 0);
      expect(fakeClient.generateCount, 0);
    } finally {
      service.dispose();
    }
  });

  test('suppresses late blocking response after cancellation', () async {
    final fakeClient = _FakeLiteRtLmRuntimeClient();
    final service = LiteRtLmService(clientFactory: () => fakeClient);

    try {
      final modelHandle = await service.loadModel(
        modelFile.path,
        const ModelParams(),
      );
      final contextHandle = service.createContext(
        modelHandle,
        const ModelParams(),
      );

      final chunks = <List<int>>[];
      final subscription = service
          .generate(contextHandle, 'hello', const GenerationParams())
          .listen(chunks.add);

      await fakeClient.generateStarted.future;
      service.cancelGeneration();
      fakeClient.generated.add('late response');
      await fakeClient.generated.close();
      await subscription.asFuture<void>();

      expect(chunks, isEmpty);
      expect(fakeClient.createConversationCount, 1);
      expect(fakeClient.cancelCount, 1);
    } finally {
      service.dispose();
    }
  });

  test('reports platform-level capabilities conservatively', () {
    final service = LiteRtLmService();

    try {
      expect(
        service.getGpuSupport(),
        Platform.isIOS ||
            Platform.isAndroid ||
            liteRtLmGateAbi() == Abi.macosArm64 ||
            liteRtLmGateAbi() == Abi.linuxX64 ||
            liteRtLmGateAbi() == Abi.windowsX64,
      );
      expect(service.getVramInfo(), (total: 0, free: 0));
    } finally {
      service.dispose();
    }
  });

  group('desktop runtime load failures', () {
    const loadMessage =
        'LiteRT-LM runtime could not be loaded on macos-arm64 '
        '(ARTIFACT_MISSING): A declared shared library for macOS is missing. '
        'Fix: Rebuild the app to restore its bundled native libraries. '
        'Verify the installed runtimes with dart run llamadart:doctor --check. '
        "Loader: Failed to load dynamic library 'libLiteRtLm.dylib'";

    test(
      'multimodal and speculative failures are not rewritten by undeclared-capability advice',
      () async {
        final loadError = LlamaBackendInitializationException(loadMessage);
        final service = LiteRtLmService(
          clientFactory: () =>
              _FakeLiteRtLmRuntimeClient(initializeError: loadError),
          readBundleCapabilities: (_) =>
              (vision: false, audio: false, speculativeDecoding: false),
          useTempCacheDir: false,
        );
        addTearDown(service.dispose);
        const params = LiteRtLmModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await expectLater(
          service
              .generate(
                context,
                'hello',
                const GenerationParams(speculativeDecoding: true),
              )
              .drain<void>(),
          throwsA(same(loadError)),
        );
        await expectLater(
          service.generateChat(context, [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                LlamaImageContent(bytes: Uint8List.fromList([1, 2, 3])),
                const LlamaTextContent('describe'),
              ],
            ),
          ], const GenerationParams()).drain<void>(),
          throwsA(same(loadError)),
        );
        await expectLater(
          service.generateChat(context, [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                LlamaAudioContent(bytes: Uint8List.fromList([1, 2, 3])),
                const LlamaTextContent('transcribe'),
              ],
            ),
          ], const GenerationParams()).drain<void>(),
          throwsA(same(loadError)),
        );
      },
    );

    test(
      'a failed bundle lookup preserves the original generation error',
      () async {
        final failure = StateError('native generation failed');
        final loadError = LlamaBackendInitializationException(loadMessage);
        final client = _FakeLiteRtLmRuntimeClient();
        var bundleProbes = 0;
        final service = LiteRtLmService(
          clientFactory: () => client,
          readBundleCapabilities: (_) {
            bundleProbes++;
            throw loadError;
          },
          useTempCacheDir: false,
        );
        addTearDown(service.dispose);
        const params = LiteRtLmModelParams(device: ComputeDevice.cpu);
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        final result = expectLater(
          service
              .generate(context, 'hello', const GenerationParams())
              .drain<void>(),
          throwsA(same(failure)),
        );
        await client.generateStarted.future;
        client.generated.addError(failure);
        await client.generated.close();
        await result;
        expect(bundleProbes, 1);
      },
    );

    test(
      'does not retry GPU audio on CPU after a library load failure',
      () async {
        debugLiteRtLmAbiOverride = Abi.macosArm64;
        addTearDown(() => debugLiteRtLmAbiOverride = null);
        final loadError = LlamaBackendInitializationException(loadMessage);
        final clients = <_FakeLiteRtLmRuntimeClient>[];
        final service = LiteRtLmService(
          clientFactory: () {
            final client = _FakeLiteRtLmRuntimeClient(
              initializeError: loadError,
            );
            clients.add(client);
            return client;
          },
          readBundleCapabilities: (_) =>
              (vision: false, audio: true, speculativeDecoding: false),
          useTempCacheDir: false,
        );
        addTearDown(service.dispose);
        const params = LiteRtLmModelParams(device: ComputeDevice.gpu);
        final model = await service.loadModel(modelFile.path, params);
        final context = service.createContext(model, params);

        await expectLater(
          service.generateChat(context, [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [
                LlamaAudioContent(bytes: Uint8List.fromList([1, 2, 3])),
              ],
            ),
          ], const GenerationParams()).drain<void>(),
          throwsA(same(loadError)),
        );
        expect(clients.single.lastAudioBackend, 'gpu');
      },
    );

    test(
      'ComputeDevice.auto does not retry on CPU after a library load failure',
      () async {
        debugLiteRtLmAbiOverride = Abi.macosArm64;
        addTearDown(() => debugLiteRtLmAbiOverride = null);
        final records = <LlamaLogRecord>[];
        LlamaLogger.instance.setLevel(LlamaLogLevel.warn);
        LlamaLogger.instance.setHandler(records.add);
        addTearDown(() {
          LlamaLogger.instance.setLevel(LlamaLogLevel.none);
          LlamaLogger.instance.setHandler(null);
        });
        final loadError = LlamaBackendInitializationException(loadMessage);
        var attempts = 0;
        final service = LiteRtLmService(
          clientFactory: () {
            attempts++;
            return _FakeLiteRtLmRuntimeClient(initializeError: loadError);
          },
          useTempCacheDir: false,
        );
        addTearDown(service.dispose);
        const params = LiteRtLmModelParams(device: ComputeDevice.auto);
        final model = await service.loadModel(modelFile.path, params);
        service.createContext(model, params);

        await expectLater(
          service.tokenize(model, 'hello', true),
          throwsA(same(loadError)),
        );
        expect(attempts, 1);
        expect(records, isEmpty);
      },
    );

    test('finish reason probe retries after the runtime is restored', () {
      var available = false;
      var probes = 0;
      final service = LiteRtLmService(
        runtimeClientFactory: () {
          probes++;
          return available
              ? LiteRtLmLegacyServiceClient(
                  _FakeLiteRtLmRuntimeClient()..finishReasons = true,
                )
              : createLiteRtLmSelectedServiceClient(
                  abi: Abi.macosArm64,
                  allowV1: false,
                  openLibrary: (_) => throw ArgumentError(
                    "Failed to load dynamic library 'libCLiteRTLM_mac.dylib': "
                    "tried: 'libCLiteRTLM_mac.dylib' (no such file).",
                  ),
                );
        },
      );
      addTearDown(service.dispose);
      expect(
        service.reportsFinishReasons,
        throwsA(isA<LlamaBackendInitializationException>()),
      );
      available = true;
      expect(service.reportsFinishReasons(), isTrue);
      expect(service.reportsFinishReasons(), isTrue);
      expect(probes, 2);
    });

    test(
      'bundle capability lookup retries after a failed library load',
      () async {
        var available = false;
        const capabilities = (
          vision: true,
          audio: false,
          speculativeDecoding: false,
        );
        final error = LlamaBackendInitializationException(loadMessage);
        final service = LiteRtLmService(
          clientFactory: _FakeLiteRtLmRuntimeClient.new,
          readBundleCapabilities: (_) => available ? capabilities : throw error,
          useTempCacheDir: false,
        );
        addTearDown(service.dispose);
        await service.loadModel(modelFile.path, const LiteRtLmModelParams());
        expect(service.bundleCapabilities, throwsA(same(error)));
        available = true;
        expect(service.bundleCapabilities(), capabilities);
      },
    );

    test('retries text and embedding after a failed library load', () async {
      final loadError = LlamaBackendInitializationException(loadMessage);
      var textAttempts = 0;
      final textService = LiteRtLmService(
        clientFactory: () => _FakeLiteRtLmRuntimeClient(
          initializeError: ++textAttempts == 1 ? loadError : null,
        )..tokenizeResult = const [1, 2],
        useTempCacheDir: false,
      );
      addTearDown(textService.dispose);
      const textParams = LiteRtLmModelParams(device: ComputeDevice.cpu);
      final textModel = await textService.loadModel(modelFile.path, textParams);
      textService.createContext(textModel, textParams);

      await expectLater(
        textService.tokenize(textModel, 'hello', true),
        throwsA(same(loadError)),
      );
      expect(await textService.tokenize(textModel, 'hello', true), isNotEmpty);
      expect(textAttempts, 2);

      final embeddingBundle = File(p.join(tempDir.path, 'embed.litertlm'));
      final header = Uint8List(32);
      ByteData.sublistView(header).setUint64(24, 33, Endian.little);
      embeddingBundle.writeAsBytesSync([...header, 0]);
      var embedAttempts = 0;
      final embedService = LiteRtLmService(
        runtimeClientFactory: () => _FakeEmbeddingRuntimeClient(
          createError: ++embedAttempts == 1 ? loadError : null,
        ),
        useTempCacheDir: false,
      );
      addTearDown(embedService.dispose);
      const embedParams = LiteRtLmModelParams(
        device: ComputeDevice.cpu,
        embeddingEngine: true,
      );
      final embedModel = await embedService.loadModel(
        embeddingBundle.path,
        embedParams,
      );
      final embedContext = embedService.createContext(embedModel, embedParams);

      await expectLater(
        embedService.embed(embedContext, const [], normalize: true),
        completes,
      );
      await expectLater(
        embedService.embed(embedContext, [
          [LiteRtLmEmbeddingPart(0, Uint8List.fromList('hi'.codeUnits))],
        ], normalize: true),
        throwsA(same(loadError)),
      );
      expect(
        await embedService.embed(embedContext, [
          [LiteRtLmEmbeddingPart(0, Uint8List.fromList('hi'.codeUnits))],
        ], normalize: true),
        [
          [1.0],
        ],
      );
      expect(embedAttempts, 2);
    });
  });
}

String _expectedAutoLiteRtLmBackend() {
  if (Platform.isAndroid || liteRtLmGateAbi() == Abi.macosArm64) {
    return 'gpu';
  }
  return 'cpu';
}

class _NpuLoadReportService extends LiteRtLmService {
  _NpuLoadReportService(LiteRtLmRuntimeClient Function() clientFactory)
    : super(clientFactory: clientFactory);

  @override
  List<String> getAvailableBackendInfo() => [liteRtLmNpuBackend];
}

const LiteRtLmTurnUsage _turnUsage = (
  promptTokens: 12,
  completionTokens: 4,
  cachedPromptTokens: null,
);

LiteRtLmRuntimeClientContract _usageReporting(
  _FakeLiteRtLmRuntimeClient client,
) => LiteRtLmLegacyServiceClient(
  client,
  readLastTurnUsage: () => client.turnUsage,
);

class _FakeLiteRtLmRuntimeClient extends LiteRtLmRuntimeClient {
  LiteRtLmNativeSettlement settlement = LiteRtLmNativeSettlement.settled;

  @override
  api.LiteRtLmNpuPlacementReport? npuPlacement;

  @override
  LiteRtLmNativeSettlement get nativeSettlement => settlement;

  _FakeLiteRtLmRuntimeClient({
    bool blockInitialize = false,
    this.initializeError,
  }) : _initializeBlocker = blockInitialize ? Completer<void>() : null {
    resetGenerated();
  }

  final Completer<void> initializeStarted = Completer<void>();
  final Completer<void> generateStarted = Completer<void>();
  late StreamController<String> _generated;
  StreamController<String> get generated => _generated;
  Stream<String> Function(Stream<String>)? wrapGeneratedStream;
  final Completer<void>? _initializeBlocker;
  final Object? initializeError;
  String? lastModelPath;
  String? lastBackend;
  String? lastVisionBackend;
  String? lastAudioBackend;
  int? lastMaxTokens;
  int? lastOutputTokens;
  int? lastMaxNumImages;
  String? lastCacheDir;
  bool? lastSpeculativeDecoding;
  int? lastMinLogLevel;
  LiteRtLmActivationDataType? lastActivationDataType;
  int? lastPrefillChunkSize;
  bool? lastParallelFileSectionLoading;
  String? lastDispatchLibDir;
  int? lastNumberOfThreads;
  int? lastSetMinLogLevel;
  double? lastTemperature;
  int? lastTopK;
  double? lastTopP;
  int? lastSeed;
  bool? lastNpuBackend;
  String? lastSystemMessage;
  List<Map<String, dynamic>>? lastMessages;
  List<Map<String, dynamic>>? lastTools;
  Map<String, dynamic>? lastExtraContext;
  String? lastTokenizeText;
  bool? lastTokenizeAddSpecial;
  List<int>? lastDetokenizeTokens;
  String? lastMessageJson;
  Map<String, dynamic>? lastMessageExtraContext;
  int? lastVisualTokenBudget;
  int? lastMaxOutputTokens;
  double? lastRepetitionPenalty;
  double? lastPresencePenalty;
  int? lastThinkingTokenBudget;
  bool jsonSchemaSupport = false;
  bool? lastJsonSchemaConfig;
  String? lastJsonSchema;
  @override
  bool get supportsJsonSchemaConstraints => jsonSchemaSupport;
  bool jsonSchemaThinking = false;
  @override
  bool get supportsJsonSchemaThinking => jsonSchemaThinking;
  bool finishReasons = true;
  @override
  bool get supportsFinishReasons => finishReasons;

  bool samplingPenalties = true;
  bool thinkingBudget = true;
  LiteRtLmFinishReason? finishReason;
  LiteRtLmTurnUsage? turnUsage;
  List<int> tokenizeResult = const <int>[];
  List<int>? Function(String text, bool addSpecial)? onTokenize;
  String? Function(List<int> tokens)? onDetokenize;
  String detokenizeResult = '';
  LiteRtLmRuntimeMetrics? metrics;
  Object? metricsError;
  void Function()? onCreateConversation;
  void Function()? onInitialize;
  String? lastPromptTemplate;
  String? lastPrompt;
  late LiteRtLmChannelAssembler responseChannelAssembler;
  final List<({String? template, bool seeded})> conversations = [];
  String Function(String? promptTemplate)? onRenderMessage;

  /// Whether this runtime has the render entry point. Without it the service
  /// creates no probe conversation.
  bool rendersMessages = false;
  int renderMessageCount = 0;
  int createConversationCount = 0;
  int generateCount = 0;
  int cancelCount = 0;
  Object? cancelError;
  int disposeCount = 0;
  Object? disposeError;

  StreamController<String> resetGenerated({
    FutureOr<void> Function()? onCancel,
  }) {
    var listened = false;
    final controller = StreamController<String>(
      onListen: () {
        listened = true;
      },
      onCancel: onCancel,
    );
    addTearDown(() async {
      // Closing an unused single-subscription controller needs a listener.
      final drained = listened
          ? null
          : controller.stream.handleError((Object _) {}).drain<void>();
      await controller.close().timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('a fake generated stream close never completed'),
      );
      await drained;
    });
    _generated = controller;
    return controller;
  }

  @override
  void configureResponseThinkingTags({
    required String startTag,
    required String endTag,
  }) {
    responseChannelAssembler = LiteRtLmChannelAssembler(
      thinkingStartTag: startTag,
      thinkingEndTag: endTag,
    );
  }

  @override
  Future<void> initialize({
    required String modelPath,
    String backend = 'gpu',
    String? visionBackend,
    String? audioBackend,
    int maxTokens = 4096,
    int outputTokens = 256,
    int? prefillTokens,
    int? maxNumImages,
    String? cacheDir,
    bool speculativeDecoding = true,
    int minLogLevel = 3,
    LiteRtLmActivationDataType? activationDataType,
    int? prefillChunkSize,
    bool? parallelFileSectionLoading,
    String? dispatchLibDir,
    int? numberOfThreads,
  }) {
    lastModelPath = modelPath;
    lastBackend = backend;
    lastVisionBackend = visionBackend;
    lastAudioBackend = audioBackend;
    lastMaxTokens = maxTokens;
    lastOutputTokens = outputTokens;
    lastMaxNumImages = maxNumImages;
    lastCacheDir = cacheDir;
    lastSpeculativeDecoding = speculativeDecoding;
    lastMinLogLevel = minLogLevel;
    lastActivationDataType = activationDataType;
    lastPrefillChunkSize = prefillChunkSize;
    lastParallelFileSectionLoading = parallelFileSectionLoading;
    lastDispatchLibDir = dispatchLibDir;
    lastNumberOfThreads = numberOfThreads;
    onInitialize?.call();
    if (!initializeStarted.isCompleted) {
      initializeStarted.complete();
    }
    final error = initializeError;
    if (error != null) {
      final blocker = _initializeBlocker;
      if (blocker != null) {
        return blocker.future.then<void>((_) => throw error);
      }
      throw error;
    }
    return _initializeBlocker?.future ?? Future<void>.value();
  }

  void completeInitialize() {
    if (_initializeBlocker != null && !_initializeBlocker.isCompleted) {
      _initializeBlocker.complete();
    }
  }

  @override
  void setMinLogLevel(int level) {
    _checkNotDisposed();
    lastSetMinLogLevel = level;
  }

  @override
  void createConversation({
    String? systemMessage,
    String? promptTemplate,
    List<Map<String, dynamic>>? messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? extraContext,
    double temperature = 0.8,
    int topK = 40,
    double topP = 0.95,
    int seed = 1,
    bool npuBackend = false,
    String? loraPath,
    bool jsonSchemaConstraints = false,
  }) {
    _checkNotDisposed();
    lastJsonSchemaConfig = jsonSchemaConstraints;
    lastTemperature = temperature;
    lastTopK = topK;
    lastTopP = topP;
    lastSeed = seed;
    lastNpuBackend = npuBackend;
    lastSystemMessage = systemMessage;
    lastPromptTemplate = promptTemplate;
    conversations.add((
      template: promptTemplate,
      seeded:
          systemMessage != null ||
          messages != null ||
          tools != null ||
          extraContext != null,
    ));
    lastMessages = messages
        ?.map(Map<String, dynamic>.from)
        .toList(growable: false);
    lastTools = tools?.map(Map<String, dynamic>.from).toList(growable: false);
    lastExtraContext = extraContext == null
        ? null
        : Map<String, dynamic>.from(extraContext);
    createConversationCount += 1;
    onCreateConversation?.call();
  }

  @override
  bool get supportsMessageRendering => rendersMessages;

  @override
  String renderMessageToString(Map<String, dynamic> message) {
    _checkNotDisposed();
    if (!rendersMessages) {
      throw ArgumentError('Failed to lookup the render symbol.');
    }
    renderMessageCount += 1;
    return onRenderMessage?.call(lastPromptTemplate) ??
        liteRtLmContentShapeProbeText;
  }

  @override
  List<int> tokenize(String text, {bool addSpecial = true}) {
    _checkNotDisposed();
    lastTokenizeText = text;
    lastTokenizeAddSpecial = addSpecial;
    return onTokenize?.call(text, addSpecial) ?? tokenizeResult;
  }

  @override
  String detokenize(List<int> tokens) {
    _checkNotDisposed();
    lastDetokenizeTokens = List<int>.from(tokens);
    return onDetokenize?.call(tokens) ?? detokenizeResult;
  }

  @override
  bool get supportsSamplingPenalties => samplingPenalties;

  @override
  bool get supportsThinkingBudget => thinkingBudget;

  @override
  LiteRtLmFinishReason? get lastFinishReason => finishReason;

  @override
  Stream<String> generate(
    String prompt, {
    int? maxOutputTokens,
    double? repetitionPenalty,
    double? presencePenalty,
  }) {
    _checkNotDisposed();
    lastPrompt = prompt;
    lastMaxOutputTokens = maxOutputTokens;
    lastRepetitionPenalty = repetitionPenalty;
    lastPresencePenalty = presencePenalty;
    lastThinkingTokenBudget = null;
    generateCount += 1;
    if (!generateStarted.isCompleted) {
      generateStarted.complete();
    }
    return wrapGeneratedStream?.call(generated.stream) ?? generated.stream;
  }

  @override
  Stream<String> generateMessageJson(
    String messageJson, {
    Map<String, dynamic>? extraContext,
    int? visualTokenBudget,
    int? maxOutputTokens,
    double? repetitionPenalty,
    double? presencePenalty,
    int? thinkingTokenBudget,
    String? jsonSchema,
  }) {
    _checkNotDisposed();
    lastMessageJson = messageJson;
    lastJsonSchema = jsonSchema;
    lastRepetitionPenalty = repetitionPenalty;
    lastPresencePenalty = presencePenalty;
    lastThinkingTokenBudget = thinkingTokenBudget;
    lastMessageExtraContext = extraContext == null
        ? null
        : Map<String, dynamic>.from(extraContext);
    lastVisualTokenBudget = visualTokenBudget;
    lastMaxOutputTokens = maxOutputTokens;
    generateCount += 1;
    if (!generateStarted.isCompleted) {
      generateStarted.complete();
    }
    return wrapGeneratedStream?.call(generated.stream) ?? generated.stream;
  }

  @override
  LiteRtLmRuntimeMetrics readMetrics({required int wallMilliseconds}) {
    _checkNotDisposed();
    final error = metricsError;
    if (error != null) {
      throw error;
    }
    final currentMetrics = metrics;
    if (currentMetrics != null) {
      return LiteRtLmRuntimeMetrics(
        inputTokens: currentMetrics.inputTokens,
        outputTokens: currentMetrics.outputTokens,
        timeToFirstTokenSeconds: currentMetrics.timeToFirstTokenSeconds,
        initSeconds: currentMetrics.initSeconds,
        prefillTokensPerSecond: currentMetrics.prefillTokensPerSecond,
        decodeTokensPerSecond: currentMetrics.decodeTokensPerSecond,
        wallMilliseconds: wallMilliseconds,
      );
    }
    return LiteRtLmRuntimeMetrics(
      inputTokens: 0,
      outputTokens: 0,
      timeToFirstTokenSeconds: null,
      initSeconds: null,
      prefillTokensPerSecond: null,
      decodeTokensPerSecond: null,
      wallMilliseconds: wallMilliseconds,
    );
  }

  @override
  void cancel() {
    _checkNotDisposed();
    cancelCount += 1;
    final error = cancelError;
    if (error != null) throw error;
  }

  @override
  void dispose() {
    disposeCount += 1;
    if (!generated.isClosed) {
      unawaited(generated.close());
    }
    final error = disposeError;
    if (error != null) throw error;
  }

  void _checkNotDisposed() {
    if (disposeCount > 0) {
      throw StateError('Fake LiteRT-LM client has been disposed.');
    }
  }
}

// FlatBuffers section header plus LlmMetadata protobuf, following LiteRT-LM
// v0.18.0 schema/core/litertlm_header_schema.fbs and runtime/proto/llm_metadata.proto.
Uint8List _thinkingBundle({
  int? modelType,
  String? template,
  bool malformedModelType = false,
}) {
  List<int> varint(int value) {
    final bytes = <int>[];
    while (value >= 128) {
      bytes.add((value & 127) | 128);
      value >>= 7;
    }
    return bytes..add(value);
  }

  final text = template == null ? null : utf8.encode(template);
  final modelTypeBytes = modelType == null
      ? null
      : [...varint((modelType << 3) | 2), malformedModelType ? 1 : 0];
  final metadata = [
    if (modelTypeBytes != null) ...[
      0x32,
      modelTypeBytes.length,
      ...modelTypeBytes,
    ],
    if (text != null) ...[0x3a, ...varint(text.length), ...text],
  ];
  final bytes = Uint8List(136 + metadata.length);
  bytes.setAll(0, ascii.encode('LITERTLM'));
  final data = ByteData.sublistView(bytes);
  data.setUint64(24, 116, Endian.little);
  const header = 32;
  for (final (offset, value) in [
    (0, 12),
    (12, 8),
    (20, 12),
    (32, 8),
    (36, 4),
    (40, 1),
    (44, 16),
    (60, 12),
  ]) {
    data.setUint32(header + offset, value, Endian.little);
  }
  for (final (offset, value) in [
    (4, 8),
    (6, 12),
    (10, 8),
    (24, 6),
    (26, 8),
    (28, 4),
    (48, 12),
    (50, 24),
    (54, 8),
    (56, 16),
    (58, 4),
  ]) {
    data.setUint16(header + offset, value, Endian.little);
  }
  data.setUint8(header + 64, 5);
  data.setUint64(header + 68, 136, Endian.little);
  data.setUint64(header + 76, bytes.length, Endian.little);
  bytes.setAll(136, metadata);
  return bytes;
}

String _nativeMessage(Object error) =>
    error is LlamaException ? error.message : (error as StateError).message;

Future<ModelCacheEntryLock> _holdCreationLock(String lockPath) async {
  const timeout = Duration(seconds: 10);
  final elapsed = Stopwatch()..start();
  final lock = await acquireModelCacheEntryLock(
    lockPath,
    throwIfCancelled: () {
      // An interrupted flock also enters the retry path.
      if (elapsed.elapsed >= timeout) {
        fail(
          'Could not acquire the creation lock at $lockPath within $timeout',
        );
      }
    },
  );
  expect(lock, isNotNull, reason: 'the file system must support locks');
  addTearDown(lock!.release);
  return lock;
}

final class _RecordingLock implements ModelCacheEntryLock {
  _RecordingLock(this._lock, {this.onRelease});

  final ModelCacheEntryLock _lock;
  final void Function()? onRelease;
  bool released = false;

  @override
  Future<void> release() {
    released = true;
    onRelease?.call();
    return _lock.release();
  }
}

final class _SignatureRuntimeClient implements LiteRtLmRuntimeClientContract {
  _SignatureRuntimeClient(this.onInitialize);

  final Object? Function(_SignatureRuntimeClient) onInitialize;
  late String backend;
  String? visionBackend;
  String? audioBackend;
  late bool speculativeDecoding;
  String? cacheDir;
  List<String>? selectedSignatures;

  @override
  Future<void> initialize({
    required String modelPath,
    String backend = 'gpu',
    String? visionBackend,
    String? audioBackend,
    int maxTokens = 4096,
    int outputTokens = 256,
    int? prefillTokens,
    int? maxNumImages,
    String? cacheDir,
    bool speculativeDecoding = true,
    int minLogLevel = 3,
    LiteRtLmActivationDataType? activationDataType,
    int? prefillChunkSize,
    bool? parallelFileSectionLoading,
    String? dispatchLibDir,
    int? numberOfThreads,
    List<String>? selectedSignatures,
  }) async {
    this.backend = backend;
    this.visionBackend = visionBackend;
    this.audioBackend = audioBackend;
    this.cacheDir = cacheDir;
    this.speculativeDecoding = speculativeDecoding;
    this.selectedSignatures = selectedSignatures;
    if (onInitialize(this) case final error?) throw error;
  }

  @override
  void configureResponseThinkingTags({
    required String startTag,
    required String endTag,
  }) {}

  @override
  ({bool vision, bool audio, bool speculativeDecoding}) bundleCapabilities(
    String modelPath,
  ) => (vision: true, audio: true, speculativeDecoding: true);

  @override
  bool get supportsMessageRendering => false;

  @override
  int? resolveDefaultVisualTokenBudget(int preferredBudget) => null;

  @override
  LiteRtLmNativeSettlement get nativeSettlement =>
      LiteRtLmNativeSettlement.settled;

  @override
  LiteRtLmTurnUsage? get lastTurnUsage => null;

  @override
  LiteRtLmFinishReason? get lastFinishReason => null;

  @override
  void createConversation({
    String? systemMessage,
    String? promptTemplate,
    List<Map<String, dynamic>>? messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? extraContext,
    double temperature = 0.8,
    int topK = 40,
    double topP = 0.95,
    int seed = 1,
    bool npuBackend = false,
    String? loraPath,
    bool jsonSchemaConstraints = false,
    bool toolCallConstraints = false,
  }) {}

  @override
  Stream<String> generate(
    String prompt, {
    int? maxOutputTokens,
    double? repetitionPenalty,
    double? presencePenalty,
  }) => Stream.value('ok');

  @override
  Stream<String> generateMessageJson(
    String messageJson, {
    Map<String, dynamic>? extraContext,
    int? visualTokenBudget,
    int? maxOutputTokens,
    double? repetitionPenalty,
    double? presencePenalty,
    int? thinkingTokenBudget,
    String? jsonSchema,
    String? toolChoiceJson,
  }) => Stream.value('ok');

  @override
  List<int> tokenize(String text, {bool addSpecial = true}) => text.codeUnits;

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeEmbeddingRuntimeClient
    implements LiteRtLmRuntimeClientContract {
  _FakeEmbeddingRuntimeClient({bool block = false, this.createError})
    : _blocker = block ? Completer<void>() : null;

  final Completer<void>? _blocker;
  final Object? createError;
  final Completer<void> createStarted = Completer<void>();
  String? modelPath;
  String? cacheDir;

  void finish() {
    final blocker = _blocker;
    if (blocker != null && !blocker.isCompleted) blocker.complete();
  }

  @override
  LiteRtLmNativeSettlement get nativeSettlement =>
      LiteRtLmNativeSettlement.settled;

  @override
  Future<LiteRtLmEmbeddingRuntimeSession> createEmbeddingSession({
    required String modelPath,
    required String backend,
    required String cacheDir,
    required int maxInputLength,
    required int numberOfThreads,
  }) async {
    this.modelPath = modelPath;
    this.cacheDir = cacheDir;
    createStarted.complete();
    await _blocker?.future;
    if (createError case final error?) throw error;
    return _FakeEmbeddingSession();
  }

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _RecoveryCancellationService extends LiteRtLmService {
  _RecoveryCancellationService(_ToolConstraintRuntimeClient client)
    : super(runtimeClientFactory: () => client);

  final probeCancelled = Completer<void>();

  @override
  void cancelToolConstraintProbe() {
    super.cancelToolConstraintProbe();
    if (!probeCancelled.isCompleted) probeCancelled.complete();
  }
}

final class _ToolConstraintRuntimeClient
    implements LiteRtLmRuntimeClientContract {
  _ToolConstraintRuntimeClient({
    required this.probeSupported,
    required this.probeAnswer,
    this.modelLacksToolConstraints = false,
    this.rendersMessages = false,
    this.jsonSchemaSupport = false,
  });

  final bool probeSupported;
  bool probeAnswer;
  bool modelLacksToolConstraints;
  final bool rendersMessages;
  final bool jsonSchemaSupport;
  Object? initializeError;
  Object? probeError;
  Future<void> Function()? beforeInitialize;
  Stream<String>? nextTurn;
  void Function()? onCancel;
  void Function()? onDispose;
  final List<(bool, String?)> engineInits = [];
  final List<int?> engineImageLimits = [];
  String? lastAudioBackend;
  final List<(String, String?)> probes = [];
  final List<bool> conversationConstraints = [];
  final List<String?> sentToolChoices = [];

  @override
  bool get supportsToolCallConstraintProbe => probeSupported;

  @override
  LiteRtLmToolConstraintProbeResult probeToolCallConstraint(
    String toolsJson, {
    String? toolChoiceJson,
  }) {
    probes.add((toolsJson, toolChoiceJson));
    if (probeError case final error?) throw error;
    if (modelLacksToolConstraints) {
      return LiteRtLmToolConstraintProbeResult.modelUnsupported;
    }
    return probeAnswer
        ? LiteRtLmToolConstraintProbeResult.supported
        : LiteRtLmToolConstraintProbeResult.rejected;
  }

  @override
  bool get supportsMessageRendering => rendersMessages;

  @override
  bool get supportsFinishReasons => true;

  @override
  bool get supportsSamplingPenalties => false;

  @override
  bool get supportsThinkingBudget => false;

  @override
  bool get supportsJsonSchemaConstraints => jsonSchemaSupport;

  @override
  bool get supportsJsonSchemaThinking => false;

  @override
  bool get supportsAsrBridge => false;

  @override
  String? get textLoraUnsupportedReason => 'unsupported';

  @override
  LiteRtLmNativeSettlement get nativeSettlement =>
      LiteRtLmNativeSettlement.settled;

  @override
  LiteRtLmFinishReason? get lastFinishReason => LiteRtLmFinishReason.stop;

  @override
  LiteRtLmTurnUsage? get lastTurnUsage => null;

  @override
  int? resolveDefaultVisualTokenBudget(int preferredBudget) => null;

  @override
  void configureResponseThinkingTags({
    required String startTag,
    required String endTag,
  }) {}

  @override
  ({bool vision, bool audio, bool speculativeDecoding})? bundleCapabilities(
    String modelPath,
  ) => (vision: false, audio: false, speculativeDecoding: false);

  @override
  Future<void> initialize({
    required String modelPath,
    String backend = 'gpu',
    String? visionBackend,
    String? audioBackend,
    int maxTokens = 4096,
    int outputTokens = 256,
    int? prefillTokens,
    int? maxNumImages,
    String? cacheDir,
    bool speculativeDecoding = true,
    int minLogLevel = 3,
    LiteRtLmActivationDataType? activationDataType,
    int? prefillChunkSize,
    bool? parallelFileSectionLoading,
    String? dispatchLibDir,
    int? numberOfThreads,
    List<String>? selectedSignatures,
  }) async {
    engineInits.add((speculativeDecoding, visionBackend));
    engineImageLimits.add(maxNumImages);
    await beforeInitialize?.call();
    if (initializeError case final error?) throw error;
    lastAudioBackend = audioBackend;
  }

  @override
  void createConversation({
    String? systemMessage,
    String? promptTemplate,
    List<Map<String, dynamic>>? messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? extraContext,
    double temperature = 0.8,
    int topK = 40,
    double topP = 0.95,
    int seed = 1,
    bool npuBackend = false,
    String? loraPath,
    bool jsonSchemaConstraints = false,
    bool toolCallConstraints = false,
  }) {
    conversationConstraints.add(toolCallConstraints);
  }

  @override
  String renderMessageToString(Map<String, dynamic> message) => 'rendered';

  @override
  Stream<String> generate(
    String prompt, {
    int? maxOutputTokens,
    double? repetitionPenalty,
    double? presencePenalty,
  }) => Stream.value('ok');

  @override
  Stream<String> generateMessageJson(
    String messageJson, {
    Map<String, dynamic>? extraContext,
    int? visualTokenBudget,
    int? maxOutputTokens,
    double? repetitionPenalty,
    double? presencePenalty,
    int? thinkingTokenBudget,
    String? jsonSchema,
    String? toolChoiceJson,
  }) {
    sentToolChoices.add(toolChoiceJson);
    final stream = nextTurn;
    nextTurn = null;
    return stream ?? Stream.value('ok');
  }

  @override
  List<int> tokenize(String text, {bool addSpecial = true}) => text.codeUnits;

  @override
  void cancel() => onCancel?.call();

  @override
  LiteRtLmRuntimeMetrics readMetrics({required int wallMilliseconds}) =>
      LiteRtLmRuntimeMetrics(
        inputTokens: 0,
        outputTokens: 0,
        timeToFirstTokenSeconds: null,
        initSeconds: null,
        prefillTokensPerSecond: null,
        decodeTokensPerSecond: null,
        wallMilliseconds: wallMilliseconds,
      );

  @override
  void dispose() => onDispose?.call();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeEmbeddingSession implements LiteRtLmEmbeddingRuntimeSession {
  @override
  api.LlamaEmbeddingCapabilities get capabilities =>
      const api.LlamaEmbeddingCapabilities();

  @override
  Future<List<double>> compute(
    List<LiteRtLmEmbeddingPart> input, {
    required bool normalize,
  }) async => [1.0];

  @override
  void dispose() {}
}
