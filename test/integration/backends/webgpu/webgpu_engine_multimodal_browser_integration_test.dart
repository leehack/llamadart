@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/web/web_backend.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' show window;

import '../../../support/fake_cross_origin_isolation.dart';

void main() {
  group('WebGPU multimodal engine integration', () {
    late JSObject bridge;
    late WebGpuLlamaBackend backend;
    late LlamaEngine engine;
    late bool mmLoaded;
    late bool sawAudioPart;
    String? lastStateSavePath;
    List<int>? lastStateSaveTokens;
    String? lastStateLoadPath;
    int? lastStateLoadCapacity;
    int? lastLoadNBatch;
    int? lastLoadNUbatch;
    bool? lastLoadUseCache;
    var modelLoadCallCount = 0;
    var failFirstWasm32StagingAbort = false;
    var failWasm64StagingUntilRemoteFetch = false;
    late List<bool?> bridgePreferMemory64Values;
    late List<bool?> loadForceRemoteFetchValues;
    late List<String> completionPrompts;
    late List<JSObject> completionOptions;
    late List<String> completionReplies;
    late bool supportsVision;
    late bool gpuActive;
    late int tokenizeCalls;

    setUp(() {
      addTearDown(fakeCrossOriginIsolation());
      globalContext.delete('__llamadartBridgeAllowAutoRemoteFetchBackend'.toJS);
      globalContext.delete('__llamadartBridgeForceRemoteFetchBackend'.toJS);
      bridge = JSObject();
      mmLoaded = false;
      sawAudioPart = false;
      lastStateSavePath = null;
      lastStateSaveTokens = null;
      lastStateLoadPath = null;
      lastStateLoadCapacity = null;
      lastLoadNBatch = null;
      lastLoadNUbatch = null;
      lastLoadUseCache = null;
      modelLoadCallCount = 0;
      failFirstWasm32StagingAbort = false;
      failWasm64StagingUntilRemoteFetch = false;
      bridgePreferMemory64Values = <bool?>[];
      loadForceRemoteFetchValues = <bool?>[];
      completionPrompts = <String>[];
      completionOptions = [];
      completionReplies = [];
      supportsVision = false;
      gpuActive = true;
      tokenizeCalls = 0;

      bridge.setProperty(
        'loadModelFromUrl'.toJS,
        ((String url, JSObject? config) {
          modelLoadCallCount += 1;
          bool? forceRemoteFetchBackend;
          if (config != null) {
            final nBatch = config.getProperty('nBatch'.toJS);
            final nUbatch = config.getProperty('nUbatch'.toJS);
            lastLoadNBatch = nBatch.isA<JSNumber>()
                ? (nBatch as JSNumber).toDartInt
                : null;
            lastLoadNUbatch = nUbatch.isA<JSNumber>()
                ? (nUbatch as JSNumber).toDartInt
                : null;
            final useCache = config.getProperty('useCache'.toJS);
            lastLoadUseCache = useCache.isA<JSBoolean>()
                ? (useCache as JSBoolean).toDart
                : null;
            final forceRemoteFetch = config.getProperty(
              'forceRemoteFetchBackend'.toJS,
            );
            forceRemoteFetchBackend = forceRemoteFetch.isA<JSBoolean>()
                ? (forceRemoteFetch as JSBoolean).toDart
                : null;
          }
          loadForceRemoteFetchValues.add(forceRemoteFetchBackend);
          if (failFirstWasm32StagingAbort && modelLoadCallCount == 1) {
            return Future<void>.error(
              Exception('Aborted(). Build with -sASSERTIONS for more info.'),
            ).toJS;
          }
          if (failWasm64StagingUntilRemoteFetch &&
              forceRemoteFetchBackend != true) {
            return Future<void>.error(
              Exception('Aborted(). Build with -sASSERTIONS for more info.'),
            ).toJS;
          }
          return Future<void>.value().toJS;
        }).toJS,
      );

      bridge.setProperty(
        'createCompletion'.toJS,
        ((String prompt, JSObject opts) {
          if (opts['warmup'].dartify() == true) {
            return Future<void>.value().toJS;
          }
          final parts = opts.getProperty('parts'.toJS);
          if (parts.isA<JSArray>()) {
            final jsParts = parts as JSArray;
            final partCount = jsParts.length;
            for (int i = 0; i < partCount; i++) {
              final rawPart = jsParts.getProperty(i.toJS);
              if (!rawPart.isA<JSObject>()) {
                continue;
              }

              final part = rawPart as JSObject;
              final type = part.getProperty('type'.toJS);
              if (type.isA<JSString>() &&
                  (type as JSString).toDart == 'audio') {
                sawAudioPart = true;
              }
            }
          }

          completionPrompts.add(prompt);
          completionOptions.add(opts);
          final onToken = opts.getProperty('onToken'.toJS) as JSFunction?;
          if (onToken != null) {
            final reply = completionReplies.isEmpty
                ? 'Hello'
                : completionReplies.removeAt(0);
            onToken.callAsFunction(null, utf8.encode(reply).toJS, reply.toJS);
          }

          return Future<void>.value().toJS;
        }).toJS,
      );

      bridge.setProperty(
        'loadMultimodalProjector'.toJS,
        ((String path) {
          mmLoaded = true;
          return Future<JSNumber>.value(1.toJS).toJS;
        }).toJS,
      );
      bridge.setProperty(
        'unloadMultimodalProjector'.toJS,
        (() {
          mmLoaded = false;
          return Future<void>.value().toJS;
        }).toJS,
      );
      bridge.setProperty('supportsVision'.toJS, (() => supportsVision).toJS);
      bridge.setProperty('supportsAudio'.toJS, (() => mmLoaded).toJS);

      bridge.setProperty(
        'tokenize'.toJS,
        ((String text, bool addSpecial) {
          tokenizeCalls++;
          final arr = JSUint32Array.withLength(3);
          arr.toDart[0] = 1;
          arr.toDart[1] = 2;
          arr.toDart[2] = 3;
          return Future<JSUint32Array>.value(arr).toJS;
        }).toJS,
      );

      bridge.setProperty(
        'detokenize'.toJS,
        ((JSArray tokens, bool special) {
          return Future<JSString>.value('decoded'.toJS).toJS;
        }).toJS,
      );

      bridge.setProperty(
        'stateSaveFile'.toJS,
        ((String path, JSArray tokens) {
          lastStateSavePath = path;
          lastStateSaveTokens = <int>[];
          for (int i = 0; i < tokens.length; i++) {
            final raw = tokens.getProperty(i.toJS);
            if (raw.isA<JSNumber>()) {
              lastStateSaveTokens!.add((raw as JSNumber).toDartInt);
            }
          }
          return Future<JSBoolean>.value(true.toJS).toJS;
        }).toJS,
      );

      bridge.setProperty(
        'stateLoadFile'.toJS,
        ((String path, int tokenCapacity) {
          lastStateLoadPath = path;
          lastStateLoadCapacity = tokenCapacity;
          final result = JSObject();
          result.setProperty(
            'tokens'.toJS,
            <JSNumber>[7.toJS, 8.toJS, 9.toJS].toJS,
          );
          return Future<JSObject>.value(result).toJS;
        }).toJS,
      );

      bridge.setProperty(
        'embed'.toJS,
        ((String text, JSObject? options) {
          var normalize = true;
          if (options != null) {
            final rawNormalize = options.getProperty('normalize'.toJS);
            if (rawNormalize.isA<JSBoolean>()) {
              normalize = (rawNormalize as JSBoolean).toDart;
            }
          }

          final vector = <double>[
            text.length.toDouble(),
            normalize ? 1.0 : 0.0,
          ];
          return Future<JSArray>.value(
            vector.map((value) => value.toJS).toList(growable: false).toJS,
          ).toJS;
        }).toJS,
      );

      bridge.setProperty(
        'embedBatch'.toJS,
        ((JSArray texts, JSObject? options) {
          var normalize = true;
          if (options != null) {
            final rawNormalize = options.getProperty('normalize'.toJS);
            if (rawNormalize.isA<JSBoolean>()) {
              normalize = (rawNormalize as JSBoolean).toDart;
            }
          }

          final vectors = JSArray();
          for (int i = 0; i < texts.length; i++) {
            final raw = texts.getProperty(i.toJS);
            final text = raw.isA<JSString>() ? (raw as JSString).toDart : '';
            final vector = JSArray();
            vector.setProperty(0.toJS, text.length.toDouble().toJS);
            vector.setProperty(1.toJS, (normalize ? 1.0 : 0.0).toJS);
            vectors.setProperty(i.toJS, vector);
          }
          return Future<JSArray>.value(vectors).toJS;
        }).toJS,
      );

      bridge.setProperty(
        'getModelMetadata'.toJS,
        (() {
          final meta = JSObject();
          meta.setProperty('general.architecture'.toJS, 'llama'.toJS);
          if (failFirstWasm32StagingAbort && modelLoadCallCount == 1) {
            meta.setProperty(
              'llamadart.webgpu.core_variant'.toJS,
              'wasm32'.toJS,
            );
            meta.setProperty(
              'llamadart.webgpu.runtime_notes'.toJS,
              'core_wasm32_active;core_abort;model_fs_write_loaded:1073741824;model_fs_write_abort'
                  .toJS,
            );
          } else if (failWasm64StagingUntilRemoteFetch &&
              loadForceRemoteFetchValues.last != true) {
            meta.setProperty(
              'llamadart.webgpu.core_variant'.toJS,
              'wasm64'.toJS,
            );
            meta.setProperty(
              'llamadart.webgpu.runtime_notes'.toJS,
              'core_wasm64_active;core_abort;model_fs_write_abort'.toJS,
            );
          }
          return meta;
        }).toJS,
      );

      bridge.setProperty('getContextSize'.toJS, (() => 1024).toJS);
      bridge.setProperty('isGpuActive'.toJS, (() => gpuActive).toJS);
      bridge.setProperty('getBackendName'.toJS, (() => 'WebGPU (Mock)').toJS);
      bridge.setProperty('cancel'.toJS, (() {}).toJS);
      bridge.setProperty(
        'dispose'.toJS,
        (() {
          return Future<void>.value().toJS;
        }).toJS,
      );
      bridge.setProperty(
        'applyChatTemplate'.toJS,
        ((JSArray messages, bool addAssistant, String? customTemplate) {
          return Future<JSString>.value('templated'.toJS).toJS;
        }).toJS,
      );

      backend = WebGpuLlamaBackend(
        bridgeFactory: ([config]) {
          if (config == null) {
            bridgePreferMemory64Values.add(null);
          } else {
            final rawPreferMemory64 = config.getProperty('preferMemory64'.toJS);
            bridgePreferMemory64Values.add(
              rawPreferMemory64.isA<JSBoolean>()
                  ? (rawPreferMemory64 as JSBoolean).toDart
                  : null,
            );
          }
          return bridge as LlamaWebGpuBridge;
        },
      );
      engine = LlamaEngine(backend);
    });

    tearDown(() async {
      await engine.dispose();
      globalContext.delete('__llamadartBridgeAllowAutoRemoteFetchBackend'.toJS);
      globalContext.delete('__llamadartBridgeForceRemoteFetchBackend'.toJS);
    });

    group('Web tool-result media', () {
      late String hermesTemplate;
      late String llama3Template;

      Future<String> template(String name) async {
        final url = Uri.base.resolve('../../../fixtures/templates/$name.jinja');
        final response = await window.fetch(url.toString().toJS).toDart;
        expect(response.ok, isTrue, reason: 'Missing template $name');
        return (await response.text().toDart).toDart;
      }

      setUpAll(() async {
        hermesTemplate = await template('Qwen3-VL-2B-Instruct');
        llama3Template = await template('Llama-3_2-3B-Instruct');
      });

      Future<void> load({
        bool? lazyGrammar = true,
        bool projector = true,
        bool vision = true,
        bool visionProbe = true,
        bool qualifiedTemplate = true,
        String? chatTemplate,
        bool routed = true,
      }) async {
        if (routed) engine = LlamaEngine(WebAutoBackend(webBackend: backend));
        supportsVision = vision;
        if (!visionProbe) bridge.delete('supportsVision'.toJS);
        if (lazyGrammar != null) {
          bridge['getCompletionCapabilities'] = (() => Future.value(
            JSObject()..['lazyGrammar'] = lazyGrammar.toJS,
          ).toJS).toJS;
        }
        await engine.loadModelFromUrl(
          'https://example.com/model.gguf',
          modelParams: ModelParams(
            contextSize: 1024,
            chatTemplate:
                chatTemplate ??
                (qualifiedTemplate ? hermesTemplate : llama3Template),
          ),
        );
        if (projector) {
          await engine.loadMultimodalProjector(
            'https://example.com/mmproj.gguf',
          );
        }
      }

      final photo = LlamaImageContent(bytes: Uint8List.fromList([20, 21]));
      List<LlamaChatMessage> history(
        LlamaContentPart result, {
        bool userImage = false,
      }) => [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            const LlamaTextContent('Take a photo.'),
            if (userImage) LlamaImageContent(bytes: Uint8List.fromList([10])),
          ],
        ),
        const LlamaChatMessage.withContent(
          role: LlamaChatRole.assistant,
          content: [
            LlamaToolCallContent(
              id: 'call_0',
              name: 'take_photo',
              arguments: {},
              rawJson: '{}',
            ),
          ],
        ),
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              id: 'call_0',
              name: 'take_photo',
              result: const {'ok': true},
              content: [result],
            ),
          ],
        ),
      ];

      const toolMarker =
          '<tool_response>\n{"ok":true}<__media__>\n</tool_response>';
      const params = GenerationParams(maxTokens: 512);
      Matcher rejects(Matcher message) => throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          message,
        ),
      );

      Future<void> rejectedBeforeDispatch(
        List<LlamaChatMessage> messages,
        Matcher message,
      ) async {
        final before = tokenizeCalls;
        await expectLater(engine.chatTemplate(messages), rejects(message));
        await expectLater(
          engine.create(messages).drain<void>(),
          rejects(message),
        );
        expect(tokenizeCalls, before);
        expect(completionPrompts, isEmpty);
      }

      for (final cpu in [false, true]) {
        test(
          'forwards tool-result media in order (${cpu ? 'CPU' : 'WebGPU'})',
          () async {
            gpuActive = !cpu;
            await load();
            expect((await engine.capabilities).toolResultMedia, {
              LlamaToolResultMedia.image,
            });
            final messages = history(photo, userImage: true);
            expect(
              (await engine.chatTemplate(messages)).prompt,
              contains(toolMarker),
            );
            await engine.create(messages, params: params).drain<void>();
            final prompt = completionPrompts.single;
            expect(prompt, contains(toolMarker));
            expect('<__media__>'.allMatches(prompt), hasLength(2));
            expect(
              prompt.indexOf('<__media__>'),
              lessThan(prompt.indexOf('<tool_response>')),
            );

            void expectOptions(
              JSObject options,
              List<List<int>> expectedBytes,
            ) {
              final parts = (options['parts']! as JSArray<JSObject>).toDart;
              expect(
                parts.map((p) => (p['bytes']! as JSUint8Array).toDart),
                expectedBytes,
              );
              expect(
                options['mediaMaxImagePixels'].dartify(),
                cpu ? 262144 : 1048576,
              );
              expect(options['mediaMaxImageEdge'].dartify(), cpu ? 704 : 1280);
              expect(options['mediaMaxPredict'].dartify(), cpu ? 160 : null);
            }

            expectOptions(completionOptions.single, [
              [10],
              [20, 21],
            ]);
            completionReplies.addAll([
              '<tool_call>\n{"name":"take_photo","arguments":{}}\n</tool_call>',
              'Red.',
            ]);
            final session = ChatSession(engine, maxContextTokens: 1024);
            final result = await session.sendWithTools(
              'Take a photo and tell me what color it shows.',
              tools: [
                ToolDefinition(
                  name: 'take_photo',
                  description: 'Take a photo.',
                  parameters: const [],
                  handler: (_) async => LlamaToolOutput(
                    output: const {'ok': true},
                    content: [photo],
                  ),
                ),
              ],
              toolChoice: ToolChoice.required,
              params: params,
            );
            expect(result.stopReason, LlamaToolLoopStopReason.completed);
            expect(result.completion.text, 'Red.');
            expect(completionPrompts.last, contains(toolMarker));
            expectOptions(completionOptions.last, [
              [20, 21],
            ]);
          },
        );
      }

      for (final (name, image) in [
        ('path', const LlamaImageContent(path: '/secret/token.png')),
        (
          'signed URL as path',
          const LlamaImageContent(
            path: 'https://example.com/photo.png?sig=secret',
          ),
        ),
        (
          'signed URL',
          const LlamaImageContent(
            url: 'https://example.com/photo.png?sig=secret',
          ),
        ),
        ('empty bytes', LlamaImageContent(bytes: Uint8List(0))),
      ]) {
        test('refuses $name before rendering or dispatch', () async {
          await load();
          await rejectedBeforeDispatch(
            history(image),
            allOf(
              contains('non-empty bytes'),
              isNot(contains('secret')),
              isNot(contains('token.png')),
            ),
          );
        });
      }

      for (final lazy in [null, false]) {
        test('refuses a legacy bridge (lazyGrammar: $lazy)', () async {
          await load(lazyGrammar: lazy, routed: false);
          expect((await engine.capabilities).supportsVision, isTrue);
          expect((await engine.capabilities).toolResultMedia, isEmpty);
          await rejectedBeforeDispatch(
            history(photo),
            allOf(contains('v0.1.75'), contains('lazyGrammar')),
          );
        });
      }

      test('reports no tool-result media without a vision probe', () async {
        await load(visionProbe: false);
        expect((await engine.capabilities).toolResultMedia, isEmpty);
        await rejectedBeforeDispatch(history(photo), contains('v0.1.75'));
      });

      test(
        'rechecks tool-result bytes after the projector probe yields',
        () async {
          await load();
          final messages = history(photo);
          final result = messages.last.parts.single as LlamaToolResultContent;
          bridge['supportsVision'] = (() {
            result.content[0] = const LlamaImageContent(
              path: 'https://example.com/photo.png?sig=secret',
            );
            return true;
          }).toJS;

          await expectLater(
            engine.create(messages).drain<void>(),
            rejects(
              allOf(contains('non-empty bytes'), isNot(contains('secret'))),
            ),
          );
          expect(completionPrompts, isEmpty);
        },
      );

      for (final (projector, vision, qualified) in [
        (false, true, true),
        (true, false, true),
        (true, true, false),
      ]) {
        test(
          'reports no tool-result media (projector: $projector, vision: $vision, template: $qualified)',
          () async {
            await load(
              projector: projector,
              vision: vision,
              qualifiedTemplate: qualified,
            );
            expect((await engine.capabilities).toolResultMedia, isEmpty);
          },
        );
      }

      for (final name in ['Qwen3_5-0_8B', 'gemma-4-E2B-it']) {
        test('admits a tool image with the $name template', () async {
          await load(chatTemplate: await template(name));
          expect((await engine.capabilities).toolResultMedia, {
            LlamaToolResultMedia.image,
          });

          await engine.create(history(photo), params: params).drain<void>();

          expect(completionPrompts.single, contains('<__media__>'));
          expect(
            '<__media__>'.allMatches(completionPrompts.single),
            hasLength(1),
          );
          final parts =
              (completionOptions.single['parts']! as JSArray<JSObject>).toDart;
          expect((parts.single['bytes']! as JSUint8Array).toDart, [20, 21]);
        });
      }

      test('audio and video tool results stay unsupported', () async {
        await load();
        await rejectedBeforeDispatch(
          history(const LlamaAudioContent(path: '/sound.wav')),
          contains('Tool-result audio'),
        );
        await rejectedBeforeDispatch(
          history(LlamaVideoContent(path: '/clip.mp4')),
          contains('Video in LlamaToolResultContent.content'),
        );
      });
    });

    test('WebGPU load bounds Gemma 4 batches for browser memory', () async {
      await engine.loadModelFromUrl(
        'https://example.com/gemma-4-E2B-it-Q4_K_S.gguf',
        modelParams: const ModelParams(contextSize: 4096, gpuLayers: 99),
      );

      expect(lastLoadNBatch, 512);
      expect(lastLoadNUbatch, 512);
      expect(lastLoadUseCache, isTrue);
    });

    test('WebGPU load retries wasm32 staging aborts with wasm64', () async {
      failFirstWasm32StagingAbort = true;

      // Use a model that is not pre-flagged for mem64 (not Gemma 4 and no size
      // hint), so the first attempt starts on wasm32 and the OOM/staging-abort
      // escalation to the wasm64 core is exercised. Known-large models like
      // Gemma 4 now start on wasm64 up front and would not hit this retry path.
      await engine.loadModelFromUrl(
        'https://example.com/large-model.gguf',
        modelParams: const ModelParams(contextSize: 4096, gpuLayers: 99),
      );

      expect(modelLoadCallCount, 2);
      expect(bridgePreferMemory64Values, <bool?>[null, true]);
      expect(loadForceRemoteFetchValues, <bool?>[null, false]);
    });

    test(
      'WebGPU load does not force remote fetch after wasm64 staging failure',
      () async {
        failWasm64StagingUntilRemoteFetch = true;

        await expectLater(
          () => engine.loadModelFromUrl(
            'https://example.com/large-model.gguf',
            modelParams: const ModelParams(
              contextSize: 4096,
              gpuLayers: 99,
              preferMemory64: true,
            ),
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.toString(),
              'message',
              allOf(
                contains('__llamadartBridgeAllowAutoRemoteFetchBackend = true'),
                contains('valid GGUF byte ranges'),
              ),
            ),
          ),
        );

        expect(modelLoadCallCount, 1);
        expect(loadForceRemoteFetchValues, <bool?>[null]);
      },
    );

    test(
      'WebGPU load retries wasm64 staging failure after explicit opt-in',
      () async {
        globalContext.setProperty(
          '__llamadartBridgeAllowAutoRemoteFetchBackend'.toJS,
          true.toJS,
        );
        failWasm64StagingUntilRemoteFetch = true;

        await engine.loadModelFromUrl(
          'https://example.com/large-model.gguf',
          modelParams: const ModelParams(
            contextSize: 4096,
            gpuLayers: 99,
            preferMemory64: true,
          ),
        );

        expect(modelLoadCallCount, 2);
        expect(loadForceRemoteFetchValues, <bool?>[null, true]);
      },
    );

    test('WebGPU load keeps Qwen3.5 0.8B browser-safe batch tuning', () async {
      await engine.loadModelFromUrl(
        'https://example.com/Qwen3.5-0.8B-Q4_K_M.gguf',
        modelParams: const ModelParams(contextSize: 4096, gpuLayers: 99),
      );

      expect(lastLoadNBatch, 32);
      expect(lastLoadNUbatch, 8);
    });

    test('WebGPU load forwards explicit batch sizing', () async {
      await engine.loadModelFromUrl(
        'https://example.com/gemma-4-E2B-it-Q4_K_S.gguf',
        modelParams: const ModelParams(
          contextSize: 4096,
          gpuLayers: 99,
          batchSize: 128,
          microBatchSize: 64,
        ),
      );

      expect(lastLoadNBatch, 128);
      expect(lastLoadNUbatch, 64);
    });

    test('WebGPU load disables cache for signed URLs', () async {
      await engine.loadModelFromUrl(
        'https://example.com/gemma-4-E2B-it-Q4_K_S.gguf?token=secret',
        modelParams: const ModelParams(contextSize: 4096, gpuLayers: 99),
      );

      expect(lastLoadUseCache, isFalse);
    });

    test('LlamaEngine create gives the bridge its marker where the part '
        'was and breaks the placeholders a message quotes', () async {
      await engine.loadModelFromUrl(
        'https://example.com/model.gguf',
        modelParams: const ModelParams(contextSize: 1024),
      );
      await engine.loadMultimodalProjector('https://example.com/mmproj.gguf');

      await engine.create(<LlamaChatMessage>[
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: <LlamaContentPart>[
            const LlamaTextContent(
              'What do <img>, <|img|>, <image>, <|image|>, [IMG], <audio>, '
              '<|audio|>, <|image_2|>, <|audio_10|>, '
              '<|vision_start|><|image_pad|><|vision_end|>, '
              '<|vision_start|><|video_pad|><|vision_end|>, <__media__> and '
              '<start_of_image> mean?',
            ),
            LlamaAudioContent(
              samples: Float32List.fromList(<double>[0.1, -0.2, 0.3]),
            ),
          ],
        ),
      ], params: const GenerationParams(maxTokens: 8)).drain<void>();

      expect(
        completionPrompts.single,
        contains(
          'What do <\u200Bimg>, <\u200B|img|>, <\u200Bimage>, '
          '<\u200B|image|>, [\u200BIMG], <\u200Baudio>, <\u200B|audio|>, '
          '<\u200B|image_2|>, <\u200B|audio_10|>, '
          '<\u200B|vision_start|><|image_pad|><|vision_end|>, '
          '<\u200B|vision_start|><|video_pad|><|vision_end|>, '
          '<\u200B__media__> and <start_of_image> mean?<__media__>',
        ),
      );
      expect('<__media__>'.allMatches(completionPrompts.single), hasLength(1));
    });

    test('LlamaEngine generate gives the bridge the prompt its caller '
        'wrote', () async {
      await engine.loadModelFromUrl(
        'https://example.com/model.gguf',
        modelParams: const ModelParams(contextSize: 1024),
      );
      await engine.loadMultimodalProjector('https://example.com/mmproj.gguf');

      await engine
          .generate(
            '<|audio|>Transcribe <__media__>.',
            parts: <LlamaContentPart>[
              LlamaAudioContent(
                samples: Float32List.fromList(<double>[0.1, -0.2, 0.3]),
              ),
            ],
            params: const GenerationParams(maxTokens: 8),
          )
          .drain<void>();

      expect(completionPrompts.single, '<|audio|>Transcribe <__media__>.');
    });

    test('LlamaEngine create forwards multimodal audio parts', () async {
      await engine.loadModelFromUrl(
        'https://example.com/model.gguf',
        modelParams: const ModelParams(contextSize: 1024),
      );
      await engine.loadMultimodalProjector('https://example.com/mmproj.gguf');

      expect(await engine.supportsAudio, isTrue);
      expect(await engine.supportsVision, isFalse);

      final chunks = await engine.create(<LlamaChatMessage>[
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: <LlamaContentPart>[
            const LlamaTextContent('Transcribe this audio.'),
            LlamaAudioContent(
              samples: Float32List.fromList(<double>[0.1, -0.2, 0.3]),
            ),
          ],
        ),
      ], params: const GenerationParams(maxTokens: 8)).toList();

      final output = chunks
          .map((chunk) => chunk.choices.first.delta.content ?? '')
          .join();

      expect(output, contains('Hello'));
      expect(sawAudioPart, isTrue);
    });

    test('LlamaEngine embed and embedBatch work via web bridge', () async {
      await engine.loadModelFromUrl(
        'https://example.com/model.gguf',
        modelParams: const ModelParams(contextSize: 1024),
      );

      final vector = await engine.embed('hello world');
      expect(vector, <double>[11.0, 1.0]);

      final rawVector = await engine.embed('hello world', normalize: false);
      expect(rawVector, <double>[11.0, 0.0]);

      final batch = await engine.embedBatch(const <String>['hello', 'dart']);
      expect(batch, <List<double>>[
        <double>[5.0, 1.0],
        <double>[4.0, 1.0],
      ]);
    });

    test('LlamaEngine state persistence forwards to web bridge', () async {
      await engine.loadModelFromUrl(
        'https://example.com/model.gguf',
        modelParams: const ModelParams(contextSize: 1024),
      );

      expect(engine.supportsStatePersistence, isTrue);

      final saved = await engine.stateSaveFile(
        '/prompt-state.bin',
        tokens: const <int>[1, 2, 3],
      );
      expect(saved, isTrue);
      expect(lastStateSavePath, '/prompt-state.bin');
      expect(lastStateSaveTokens, <int>[1, 2, 3]);

      final restored = await engine.stateLoadFile(
        '/prompt-state.bin',
        tokenCapacity: 1024,
      );
      expect(restored.tokens, <int>[7, 8, 9]);
      expect(lastStateLoadPath, '/prompt-state.bin');
      expect(lastStateLoadCapacity, 1024);
    });
  });
}
