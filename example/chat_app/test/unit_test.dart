import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/models/chat_settings.dart';
import 'package:llamadart_chat_example/models/downloadable_model.dart';
import 'package:llamadart_chat_example/providers/chat_provider.dart';
import 'package:llamadart_chat_example/services/chat_service.dart';
import 'package:llamadart_chat_example/services/chat_session_service.dart';
import 'package:llamadart_chat_example/services/model_service_base.dart'
    as app_model_service;
import 'package:path/path.dart' as p;

import 'mocks.dart';
import 'support/litert_web_runtime_fake.dart'
    if (dart.library.js_interop) 'support/litert_web_runtime_fake_web.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ChatProvider provider;
  late MockChatService mockChatService;
  late MockSettingsService mockSettingsService;
  late MockLlamaEngine mockEngine;

  setUp(() async {
    mockEngine = MockLlamaEngine();
    mockChatService = MockChatService(engine: mockEngine);
    mockSettingsService = MockSettingsService();
    final initialSettings = const ChatSettings(modelPath: "test_model.gguf");
    mockSettingsService.settings = initialSettings;

    provider = ChatProvider(
      chatService: mockChatService,
      settingsService: mockSettingsService,
      initialSettings: initialSettings,
    );
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  group('ChatProvider Unit Tests', () {
    test('Initial state', () {
      expect(provider.messages, isEmpty);
      expect(provider.isInitializing, isFalse);
      expect(provider.settings.toolsEnabled, isFalse);
    });

    test('active model name omits remote URL credentials', () {
      final credentialedProvider = ChatProvider(
        chatService: MockChatService(),
        settingsService: MockSettingsService(),
        initialSettings: const ChatSettings(
          modelPath:
              'https://example.com/models/tiny.gguf?token=secret#signed-fragment',
        ),
      );
      addTearDown(credentialedProvider.dispose);

      expect(credentialedProvider.activeModelName, 'tiny.gguf');
    });

    test('loadModel success', () async {
      await provider.loadModel();

      expect(provider.isLoaded, isTrue);
      expect(provider.error, isNull);

      expect(
        provider.messages.any(
          (m) => m.text.contains('Model loaded successfully'),
        ),
        isTrue,
      );
      expect(mockEngine.initialized, isTrue);
      expect(provider.maxGenerationTokens, greaterThan(0));
    });

    test(
      'managed catalog direct load rejects invalid cached artifacts',
      () async {
        if (kIsWeb) {
          return;
        }
        final model = DownloadableModel.defaultModels.singleWhere(
          (candidate) => candidate.name == 'Gemma 4 E2B it',
        );
        final modelSource = model.modelSource as RemoteModelAssetSource;
        final projectorSource =
            model.multimodalProjectorSource as RemoteModelAssetSource;
        final modelsDir = p.absolute('managed-catalog-cache');
        final settings = ChatSettings(
          modelPath: p.join(modelsDir, modelSource.filename),
          mmprojPath: p.join(modelsDir, projectorSource.filename),
          preferredBackend: GpuBackend.cpu,
        );

        for (final entry
            in <
              ({
                bool model,
                bool projector,
                String? sharedProjector,
                String error,
              })
            >[
              (
                model: false,
                projector: true,
                sharedProjector: null,
                error: 'model is incomplete or does not match',
              ),
              (
                model: true,
                projector: false,
                sharedProjector: null,
                error: 'multimodal projector is incomplete or does not match',
              ),
              (
                model: true,
                projector: true,
                sharedProjector: p.join(
                  modelsDir,
                  'shared',
                  projectorSource.filename,
                ),
                error: 'multimodal projector is incomplete or does not match',
              ),
            ]) {
          final engine = MockLlamaEngine();
          final modelService = _RecordingModelService(
            modelsDir: modelsDir,
            cacheState: app_model_service.ModelProfileCacheState(
              model: app_model_service.ModelAssetCacheState(
                role: ModelAssetRole.model,
                label: modelSource.filename,
                isAvailable: entry.model,
              ),
              multimodalProjector: app_model_service.ModelAssetCacheState(
                role: ModelAssetRole.multimodalProjector,
                label: projectorSource.filename,
                isAvailable: entry.projector,
                sharedPath: entry.sharedProjector,
              ),
            ),
          );
          final invalidProvider = ChatProvider(
            chatService: MockChatService(engine: engine),
            settingsService: MockSettingsService()..settings = settings,
            modelService: modelService,
            initialSettings: settings,
          );
          addTearDown(invalidProvider.dispose);

          await invalidProvider.loadModel();

          expect(invalidProvider.isLoaded, isFalse);
          expect(invalidProvider.error, contains(entry.error));
          expect(engine.lastLoadedModelPath, isNull);
          expect(modelService.cacheStateCalls, 1);
        }
      },
    );

    test(
      'managed Gemma cache migrates the persisted aggregate size hint',
      () async {
        if (kIsWeb) {
          return;
        }
        final model = DownloadableModel.defaultModels.singleWhere(
          (candidate) => candidate.name == 'Gemma 4 E2B it',
        );
        final modelSource = model.modelSource as RemoteModelAssetSource;
        final projectorSource =
            model.multimodalProjectorSource as RemoteModelAssetSource;
        final modelsDir = p.absolute('managed-catalog-cache');
        final settings = ChatSettings(
          modelPath: p.join(modelsDir, modelSource.filename),
          mmprojPath: p.join(modelsDir, projectorSource.filename),
          preferredBackend: GpuBackend.cpu,
          modelBytesHint: 3043927168,
        );
        final settingsService = MockSettingsService()..settings = settings;
        final modelService = _RecordingModelService(
          modelsDir: modelsDir,
          cacheState: app_model_service.ModelProfileCacheState(
            model: app_model_service.ModelAssetCacheState(
              role: ModelAssetRole.model,
              label: modelSource.filename,
              isAvailable: true,
            ),
            multimodalProjector: app_model_service.ModelAssetCacheState(
              role: ModelAssetRole.multimodalProjector,
              label: projectorSource.filename,
              isAvailable: true,
            ),
          ),
        );
        final managedProvider = ChatProvider(
          chatService: MockChatService(engine: MockLlamaEngine()),
          settingsService: settingsService,
          modelService: modelService,
          initialSettings: settings,
        );
        addTearDown(managedProvider.dispose);

        await managedProvider.loadModel();

        expect(managedProvider.isLoaded, isTrue);
        expect(
          managedProvider.settings.modelBytesHint,
          model.sizeBytesFor(web: false),
        );
        expect(
          settingsService.settings.modelBytesHint,
          model.sizeBytesFor(web: false),
        );
      },
    );

    test(
      'stale iOS managed paths relocate to the validated current cache',
      () async {
        if (kIsWeb) {
          return;
        }
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final model = DownloadableModel.defaultModels.singleWhere(
          (candidate) => candidate.name == 'Gemma 4 E2B it',
        );
        final modelSource = model.modelSource as RemoteModelAssetSource;
        final projectorSource =
            model.multimodalProjectorSource as RemoteModelAssetSource;
        final staleModelsDir = p.join(
          p.separator,
          'var',
          'mobile',
          'Containers',
          'Data',
          'Application',
          'OLD',
          'Library',
          'Caches',
          'models',
        );
        final currentModelsDir = p.join(
          p.separator,
          'var',
          'mobile',
          'Containers',
          'Data',
          'Application',
          'NEW',
          'Library',
          'Caches',
          'models',
        );
        final staleSettings = ChatSettings(
          modelPath: p.join(staleModelsDir, modelSource.filename),
          mmprojPath: p.join(staleModelsDir, projectorSource.filename),
          preferredBackend: GpuBackend.cpu,
          modelBytesHint: 3043927168,
        );
        final settingsService = MockSettingsService()..settings = staleSettings;
        final engine = MockLlamaEngine();
        final modelService = _RecordingModelService(
          modelsDir: currentModelsDir,
          cacheState: app_model_service.ModelProfileCacheState(
            model: app_model_service.ModelAssetCacheState(
              role: ModelAssetRole.model,
              label: modelSource.filename,
              isAvailable: true,
            ),
            multimodalProjector: app_model_service.ModelAssetCacheState(
              role: ModelAssetRole.multimodalProjector,
              label: projectorSource.filename,
              isAvailable: true,
            ),
          ),
        );
        final relocatedProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: settingsService,
          modelService: modelService,
          initialSettings: staleSettings,
        );
        addTearDown(relocatedProvider.dispose);

        await relocatedProvider.loadModel();

        final expectedModelPath = p.join(
          currentModelsDir,
          modelSource.filename,
        );
        final expectedProjectorPath = p.join(
          currentModelsDir,
          projectorSource.filename,
        );
        expect(relocatedProvider.isLoaded, isTrue);
        expect(engine.lastLoadedModelPath, expectedModelPath);
        expect(engine.lastLoadedMmprojPath, expectedProjectorPath);
        expect(relocatedProvider.settings.modelPath, expectedModelPath);
        expect(relocatedProvider.settings.mmprojPath, expectedProjectorPath);
        expect(settingsService.settings.modelPath, expectedModelPath);
        expect(settingsService.settings.mmprojPath, expectedProjectorPath);
        expect(
          settingsService.settings.modelBytesHint,
          model.sizeBytesFor(web: false),
        );
        expect(modelService.cacheStateCalls, 1);
      },
    );

    test(
      'stale iOS managed paths do not relocate from an invalid current cache',
      () async {
        if (kIsWeb) {
          return;
        }
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final model = DownloadableModel.defaultModels.singleWhere(
          (candidate) => candidate.name == 'Gemma 4 E2B it',
        );
        final modelSource = model.modelSource as RemoteModelAssetSource;
        final projectorSource =
            model.multimodalProjectorSource as RemoteModelAssetSource;
        final staleSettings = ChatSettings(
          modelPath: p.join(
            p.separator,
            'var',
            'mobile',
            'Containers',
            'Data',
            'Application',
            'OLD',
            'Library',
            'Caches',
            'models',
            modelSource.filename,
          ),
          mmprojPath: p.join(
            p.separator,
            'var',
            'mobile',
            'Containers',
            'Data',
            'Application',
            'OLD',
            'Library',
            'Caches',
            'models',
            projectorSource.filename,
          ),
          preferredBackend: GpuBackend.cpu,
        );
        for (final entry in <({bool model, bool projector, String error})>[
          (model: false, projector: true, error: 'model is incomplete'),
          (
            model: true,
            projector: false,
            error: 'multimodal projector is incomplete',
          ),
        ]) {
          final settingsService = MockSettingsService()
            ..settings = staleSettings;
          final engine = MockLlamaEngine();
          final modelService = _RecordingModelService(
            modelsDir: p.join(
              p.separator,
              'var',
              'mobile',
              'Containers',
              'Data',
              'Application',
              'NEW',
              'Library',
              'Caches',
              'models',
            ),
            cacheState: app_model_service.ModelProfileCacheState(
              model: app_model_service.ModelAssetCacheState(
                role: ModelAssetRole.model,
                label: modelSource.filename,
                isAvailable: entry.model,
              ),
              multimodalProjector: app_model_service.ModelAssetCacheState(
                role: ModelAssetRole.multimodalProjector,
                label: projectorSource.filename,
                isAvailable: entry.projector,
              ),
            ),
          );
          final invalidProvider = ChatProvider(
            chatService: MockChatService(engine: engine),
            settingsService: settingsService,
            modelService: modelService,
            initialSettings: staleSettings,
          );
          addTearDown(invalidProvider.dispose);

          await invalidProvider.loadModel();

          expect(invalidProvider.isLoaded, isFalse);
          expect(invalidProvider.error, contains(entry.error));
          expect(engine.lastLoadedModelPath, isNull);
          expect(settingsService.settings.modelPath, staleSettings.modelPath);
          expect(settingsService.settings.mmprojPath, staleSettings.mmprojPath);
        }
      },
    );

    test(
      'manual model and projector paths bypass catalog-only assumptions',
      () async {
        if (kIsWeb) {
          return;
        }
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final model = DownloadableModel.defaultModels.singleWhere(
          (candidate) => candidate.name == 'Gemma 4 E2B it',
        );
        final source = model.modelSource as RemoteModelAssetSource;
        final modelsDir = p.absolute('managed-catalog-cache');
        final manualPath = p.join(
          p.separator,
          'custom-models',
          source.filename,
        );
        final modelService = _RecordingModelService(modelsDir: modelsDir);
        final engine = MockLlamaEngine();
        final manualProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: MockSettingsService(),
          modelService: modelService,
          initialSettings: ChatSettings(
            modelPath: manualPath,
            preferredBackend: GpuBackend.cpu,
          ),
        );
        addTearDown(manualProvider.dispose);

        await manualProvider.loadModel();

        expect(manualProvider.isLoaded, isTrue);
        expect(engine.lastLoadedModelPath, manualPath);
        expect(modelService.cacheStateCalls, 0);

        const customHint = 123456789;
        final customProjectorSettings = ChatSettings(
          modelPath: p.join(modelsDir, source.filename),
          mmprojPath: p.join('custom-models', 'custom-mmproj.gguf'),
          preferredBackend: GpuBackend.cpu,
          modelBytesHint: customHint,
        );
        final customProjectorService = _RecordingModelService(
          modelsDir: modelsDir,
          cacheState: app_model_service.ModelProfileCacheState(
            model: app_model_service.ModelAssetCacheState(
              role: ModelAssetRole.model,
              label: source.filename,
              isAvailable: true,
            ),
            multimodalProjector: app_model_service.ModelAssetCacheState(
              role: ModelAssetRole.multimodalProjector,
              label: 'catalog-mmproj.gguf',
              isAvailable: false,
            ),
          ),
        );
        final customProjectorProvider = ChatProvider(
          chatService: MockChatService(engine: MockLlamaEngine()),
          settingsService: MockSettingsService(),
          modelService: customProjectorService,
          initialSettings: customProjectorSettings,
        );
        addTearDown(customProjectorProvider.dispose);

        await customProjectorProvider.loadModel();

        expect(customProjectorProvider.isLoaded, isTrue);
        expect(customProjectorProvider.settings.modelBytesHint, customHint);
        expect(customProjectorService.cacheStateCalls, 1);
      },
    );

    const defaultTemplateKey = 'tokenizer.chat_template';
    const toolTemplateKey = 'tokenizer.chat_template.tool_use';
    const harmonyXmlTemplate =
        '<|channel|>analysis<|constrain|>xml rfl:parameter {{ messages }}';
    const gptOssTemplate = '<|channel|>analysis {{ messages }}';

    for (final key in [defaultTemplateKey, toolTemplateKey]) {
      test('loadModel refuses Harmony XML tools in $key', () async {
        const settings = ChatSettings(
          modelPath: 'beam.gguf',
          toolsEnabled: true,
        );
        final settingsService = MockSettingsService()..settings = settings;
        final provider = ChatProvider(
          chatService: MockChatService(
            engine: _MetadataEngine({
              defaultTemplateKey: gptOssTemplate,
              key: harmonyXmlTemplate,
            }),
          ),
          settingsService: settingsService,
          initialSettings: settings,
        );
        addTearDown(provider.dispose);

        await provider.loadModel();

        expect(provider.isLoaded, isTrue);
        expect(provider.templateSupportsTools, isFalse);
        expect(provider.settings.toolsEnabled, isFalse);
        expect(settingsService.settings.toolsEnabled, isFalse);
        final reason = ChatTemplateEngine.toolCallsUnsupportedReason(
          ChatFormat.harmonyXml,
        )!;
        expect(provider.toolCallingUnsupportedReason, reason);
        expect(
          provider.messages
              .where((message) => message.isInfo)
              .map((m) => m.text),
          contains(contains(reason)),
        );

        provider.updateToolsEnabled(true);

        expect(provider.settings.toolsEnabled, isFalse);
        expect(provider.messages.last.isInfo, isTrue);
        expect(provider.messages.last.text, contains(reason));

        await provider.unloadModel();
        expect(provider.templateSupportsTools, isTrue);
        expect(provider.toolCallingUnsupportedReason, isNull);
      });
    }

    test('loadModel keeps GPT-OSS tools enabled', () async {
      const settings = ChatSettings(
        modelPath: 'gpt-oss.gguf',
        toolsEnabled: true,
      );
      final provider = ChatProvider(
        chatService: MockChatService(
          engine: _MetadataEngine(const {defaultTemplateKey: gptOssTemplate}),
        ),
        settingsService: MockSettingsService()..settings = settings,
        initialSettings: settings,
      );
      addTearDown(provider.dispose);

      await provider.loadModel();

      expect(provider.isLoaded, isTrue);
      expect(provider.templateSupportsTools, isTrue);
      expect(provider.settings.toolsEnabled, isTrue);
      expect(provider.toolCallingUnsupportedReason, isNull);
    });

    test(
      'loadModel disables structured controls for a single-turn runtime',
      () async {
        final initialSettings = const ChatSettings(
          modelPath: 'https://example.com/gemma-4-web.litertlm',
          toolsEnabled: true,
          thinkingEnabled: true,
        );
        final settingsService = MockSettingsService()
          ..settings = initialSettings;
        final liteRtWebProvider = ChatProvider(
          chatService: MockChatService(
            engine:
                _MetadataEngine(const {
                    'general.architecture': 'litert-lm',
                    'tokenizer.chat_template':
                        '{% for message in messages %}{% if loop.last %}{{ message["content"] }}{% endif %}{% endfor %}',
                  })
                  ..loadedCapabilities = const LlamaEngineCapabilities(
                    isSupported: true,
                    runtime: LlamaRuntime.liteRtLm,
                  ),
          ),
          settingsService: settingsService,
          enableWebModelPrefetch: false,
          initialSettings: initialSettings,
        );
        addTearDown(liteRtWebProvider.dispose);

        await liteRtWebProvider.loadModel();

        expect(liteRtWebProvider.templateSupportsTools, isFalse);
        expect(liteRtWebProvider.thinkingControlsSupported, isFalse);
        expect(liteRtWebProvider.settings.toolsEnabled, isFalse);
        expect(liteRtWebProvider.settings.thinkingEnabled, kIsWeb);
        expect(
          liteRtWebProvider.messages.map((message) => message.text),
          containsAll(<Matcher>[
            contains(
              kIsWeb
                  ? 'the model uses its default thinking behavior'
                  : 'it passes only the latest message to the model',
            ),
            contains('it does not pass tools to the model'),
          ]),
        );

        liteRtWebProvider.updateToolsEnabled(true);
        liteRtWebProvider.updateThinkingEnabled(true);

        expect(liteRtWebProvider.settings.toolsEnabled, isFalse);
        expect(liteRtWebProvider.settings.thinkingEnabled, kIsWeb);
      },
    );

    test('loadModel turns tools on for LiteRT-LM Web tool calling once its '
        'runtime reports truncation', () async {
      final initialSettings = const ChatSettings(
        modelPath: 'https://example.com/gemma-4-web.litertlm',
        toolsEnabled: true,
      );
      final provider = ChatProvider(
        chatService: MockChatService(
          engine:
              _MetadataEngine(const {
                  'general.architecture': 'litert-lm',
                  'llamadart.chat_template.parsing':
                      '<tool_call>{% for message in messages %}{{ message["content"] }}{% endfor %}',
                }, backend: _LimitReportingBackend(null))
                ..loadedCapabilities = const LlamaEngineCapabilities(
                  isSupported: true,
                  runtime: LlamaRuntime.liteRtLm,
                  supportsMultiTurnChat: true,
                  supportsToolCalling: true,
                ),
        ),
        settingsService: MockSettingsService()..settings = initialSettings,
        enableWebModelPrefetch: false,
        initialSettings: initialSettings,
      );
      addTearDown(provider.dispose);

      await provider.loadModel();

      expect(provider.templateSupportsTools, isTrue);
      expect(provider.settings.toolsEnabled, isTrue);
    });

    for (final (name, backend) in [
      ('has no truncation report', MockLlamaBackend()),
      ('reports no truncation', _LimitReportingBackend('No token counts.')),
    ]) {
      test('loadModel keeps tools off on the Web for LiteRT-LM tool calling '
          'whose runtime $name', () async {
        final initialSettings = const ChatSettings(
          modelPath: 'https://example.com/gemma-4-web.litertlm',
          toolsEnabled: true,
        );
        final provider = ChatProvider(
          chatService: MockChatService(
            engine:
                _MetadataEngine(const {
                    'general.architecture': 'litert-lm',
                    'llamadart.chat_template.parsing':
                        '<tool_call>{% for message in messages %}{{ message["content"] }}{% endfor %}',
                  }, backend: backend)
                  ..loadedCapabilities = const LlamaEngineCapabilities(
                    isSupported: true,
                    runtime: LlamaRuntime.liteRtLm,
                    supportsMultiTurnChat: true,
                    supportsToolCalling: true,
                  ),
          ),
          settingsService: MockSettingsService()..settings = initialSettings,
          enableWebModelPrefetch: false,
          initialSettings: initialSettings,
        );
        addTearDown(provider.dispose);

        await provider.loadModel();

        // Native LiteRT-LM keeps tools on.
        expect(provider.templateSupportsTools, !kIsWeb);
        expect(provider.settings.toolsEnabled, !kIsWeb);
        if (kIsWeb) {
          expect(
            provider.messages.map((message) => message.text),
            contains(contains('runs tool calls automatically')),
          );
        }
      });
    }

    test(
      'loadModel detects tool support from the LiteRT-LM parsing template',
      () async {
        final initialSettings = const ChatSettings(
          modelPath: 'https://example.com/Qwen3.5-0.8B_int8.litertlm',
          toolsEnabled: true,
        );
        final settingsService = MockSettingsService()
          ..settings = initialSettings;
        final provider = ChatProvider(
          chatService: MockChatService(
            engine:
                _MetadataEngine(const {
                    'general.architecture': 'litert-lm',
                    'tokenizer.chat_template':
                        '{% for message in messages %}{{ message["content"] }}{% endfor %}',
                    'llamadart.chat_template.parsing':
                        '<tool_call>{% for message in messages %}{{ message["content"] }}{% endfor %}',
                  })
                  ..loadedCapabilities = const LlamaEngineCapabilities(
                    isSupported: true,
                    runtime: LlamaRuntime.liteRtLm,
                    supportsMultiTurnChat: true,
                    supportsToolCalling: true,
                  ),
          ),
          settingsService: settingsService,
          enableWebModelPrefetch: false,
          initialSettings: initialSettings,
        );
        addTearDown(provider.dispose);

        await provider.loadModel();

        expect(provider.templateSupportsTools, isTrue);
        expect(provider.settings.toolsEnabled, isTrue);
      },
      // On the Web the app needs the runtime's truncation report (#919).
      testOn: 'vm',
    );

    test(
      'web remote load prefetches model before runtime load and shows download stage',
      () async {
        final webEngine = MockLlamaEngine();
        final modelService = _RecordingModelService();
        final webProvider = ChatProvider(
          chatService: ChatService(engine: webEngine),
          settingsService: mockSettingsService,
          modelService: modelService,
          enableWebModelPrefetch: true,
          initialSettings: const ChatSettings(
            modelPath: 'https://example.com/models/tiny.gguf',
            mmprojPath: 'https://example.com/models/mmproj.gguf',
          ),
        );
        addTearDown(webProvider.dispose);

        final labels = <String>[];
        final progress = <double>[];
        webProvider.addListener(() {
          labels.add(webProvider.activeBackend);
          progress.add(webProvider.loadingProgress);
        });

        await webProvider.loadModel();

        expect(modelService.downloadCalls, 1);
        expect(modelService.lastModel?.url, webProvider.settings.modelPath);
        expect(modelService.lastModel?.mmprojUrl, isNull);
        expect(webEngine.lastLoadedModelUrl, webProvider.settings.modelPath);
        expect(webProvider.isLoaded, isTrue);
        expect(webProvider.error, isNull);
        expect(labels, contains('Downloading model 50%'));
        expect(labels, contains('Preparing WebGPU runtime...'));
        expect(labels, contains('Loading model into memory...'));
        expect(progress.any((value) => value > 0.14 && value < 0.72), isTrue);
      },
    );

    test('a busy browser prefetch does not start a second download', () async {
      const firstUrl = 'https://example.com/models/first.gguf';
      const secondUrl = 'https://example.com/models/second.gguf';
      final downloading = Completer<void>();
      final finish = Completer<void>();
      final engine = MockLlamaEngine();
      final modelService = _RecordingModelService(
        holdDownload: () async {
          if (downloading.isCompleted) return;
          downloading.complete();
          await finish.future;
        },
      );
      final provider = ChatProvider(
        chatService: ChatService(engine: engine),
        settingsService: mockSettingsService,
        modelService: modelService,
        enableWebModelPrefetch: true,
        initialSettings: const ChatSettings(modelPath: firstUrl),
      );
      addTearDown(provider.dispose);
      final first = provider.loadModel();
      Future<ModelLoadResult>? second;
      try {
        await downloading.future.timeout(const Duration(seconds: 5));
        provider.updateModelPath(secondUrl);
        second = provider.loadModel();
        expect(
          await second.timeout(const Duration(seconds: 1)),
          ModelLoadResult.skipped,
        );
      } finally {
        finish.complete();
        await first;
        await second;
      }
      expect(modelService.downloadCalls, 1);
      expect(modelService.lastModel?.url, firstUrl);
      expect(engine.lastLoadedModelUrl, secondUrl);
      expect(provider.isLoaded, isTrue);
    });

    test('web remote load skips cache prefetch for credentialed urls', () async {
      final webEngine = MockLlamaEngine();
      final modelService = _RecordingModelService();
      final webProvider = ChatProvider(
        chatService: ChatService(engine: webEngine),
        settingsService: mockSettingsService,
        modelService: modelService,
        enableWebModelPrefetch: true,
        initialSettings: const ChatSettings(
          modelPath:
              'https://user:pass@example.com/models/tiny.gguf?token=secret#frag',
          mmprojPath: 'https://example.com/models/mmproj.gguf?sig=secret',
        ),
      );
      addTearDown(webProvider.dispose);

      final labels = <String>[];
      webProvider.addListener(() {
        labels.add(webProvider.activeBackend);
      });

      await webProvider.loadModel();

      expect(modelService.downloadCalls, 0);
      expect(webEngine.lastLoadedModelUrl, webProvider.settings.modelPath);
      expect(webProvider.isLoaded, isTrue);
      expect(webProvider.error, isNull);
      expect(
        labels,
        contains(
          'Browser cache skipped for credentialed URL; loading from network...',
        ),
      );
    });

    test(
      'web remote load skips prefetch when cache bridge is unavailable',
      () async {
        final webEngine = MockLlamaEngine();
        final modelService = _RecordingModelService(supportsPrefetch: false);
        final webProvider = ChatProvider(
          chatService: ChatService(engine: webEngine),
          settingsService: mockSettingsService,
          modelService: modelService,
          enableWebModelPrefetch: true,
          initialSettings: const ChatSettings(
            modelPath: 'https://example.com/models/tiny.gguf',
          ),
        );
        addTearDown(webProvider.dispose);

        await webProvider.loadModel();

        expect(modelService.downloadCalls, 0);
        expect(webEngine.lastLoadedModelUrl, webProvider.settings.modelPath);
        expect(webProvider.isLoaded, isTrue);
        expect(webProvider.error, isNull);
      },
    );

    test(
      'web remote load falls back to network when browser cache storage fails',
      () async {
        final webEngine = MockLlamaEngine();
        final modelService = _RecordingModelService(
          downloadError: Exception(
            'Failed to store prefetched model in browser cache.',
          ),
        );
        final webProvider = ChatProvider(
          chatService: ChatService(engine: webEngine),
          settingsService: mockSettingsService,
          modelService: modelService,
          enableWebModelPrefetch: true,
          initialSettings: const ChatSettings(
            modelPath: 'https://example.com/models/tiny.gguf',
          ),
        );
        addTearDown(webProvider.dispose);

        final labels = <String>[];
        webProvider.addListener(() {
          labels.add(webProvider.activeBackend);
        });

        await webProvider.loadModel();

        expect(modelService.downloadCalls, 1);
        expect(webEngine.lastLoadedModelUrl, webProvider.settings.modelPath);
        expect(webProvider.isLoaded, isTrue);
        expect(webProvider.error, isNull);
        expect(
          labels,
          contains('Browser cache unavailable; loading from network...'),
        );
      },
    );

    test(
      'web prefetch failure redacts signed urls from user-facing error',
      () async {
        final webProvider = ChatProvider(
          chatService: ChatService(engine: MockLlamaEngine()),
          settingsService: mockSettingsService,
          modelService: _RecordingModelService(
            downloadError: DioException(
              requestOptions: RequestOptions(
                path: 'https://example.com/models/tiny.gguf?token=secret',
              ),
              message:
                  'Failed https://user:pass@example.com/models/tiny.gguf?token=secret#frag',
            ),
          ),
          enableWebModelPrefetch: true,
          initialSettings: const ChatSettings(
            modelPath: 'https://example.com/models/tiny.gguf',
          ),
        );
        addTearDown(webProvider.dispose);

        await webProvider.loadModel();

        expect(webProvider.isLoaded, isFalse);
        expect(webProvider.error, isNotNull);
        expect(
          webProvider.error,
          contains('https://example.com/models/tiny.gguf'),
        );
        expect(webProvider.error, isNot(contains('token=secret')));
        expect(webProvider.error, isNot(contains('user:pass')));
        expect(webProvider.error, isNot(contains('#frag')));
      },
    );

    test(
      'web reload unloads existing runtime before prefetch can fail',
      () async {
        final webEngine = _UnloadRecordingEngine()..initialized = true;
        final webProvider = ChatProvider(
          chatService: ChatService(engine: webEngine),
          settingsService: mockSettingsService,
          modelService: _RecordingModelService(
            downloadError: Exception('offline'),
          ),
          enableWebModelPrefetch: true,
          initialSettings: const ChatSettings(
            modelPath: 'https://example.com/models/tiny.gguf',
          ),
        );
        addTearDown(webProvider.dispose);

        await webProvider.loadModel();

        expect(webEngine.unloadModelCalls, 1);
        expect(webEngine.initialized, isFalse);
        expect(webProvider.isLoaded, isFalse);
      },
    );

    test('loadConfiguredMmproj attaches projector to loaded model', () async {
      await provider.loadModel();
      provider.updateMmprojPath('test-mmproj.gguf');

      final loaded = await provider.loadConfiguredMmproj();

      expect(loaded, isTrue);
      expect(provider.hasConfiguredMmproj, isTrue);
      expect(provider.isMmprojLoaded, isTrue);
      expect(mockEngine.loadMultimodalProjectorCalls, 1);
    });

    test('dedicated TTS profile synthesizes complete PCM output', () async {
      final ttsProvider = ChatProvider(
        chatService: mockChatService,
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(
          modelPath: 'qwen3-tts.gguf',
          mmprojPath: 'qwen3-tts-mmproj.gguf',
          modelSupportsTextToSpeech: true,
          temperature: 0.8,
          topK: 40,
          topP: 0.95,
          maxTokens: 512,
        ),
      );
      addTearDown(ttsProvider.dispose);

      await ttsProvider.loadModel();
      expect(ttsProvider.supportsTextToSpeech, isTrue);
      expect(ttsProvider.canSynthesizeSpeech, isTrue);

      final completed = await ttsProvider.synthesizeSpeech(
        'Hello from llamadart.',
        language: 'English',
        speakerReference: SpeechAudioBytesInput(Uint8List.fromList([1, 2, 3])),
      );

      expect(completed, isTrue);
      expect(ttsProvider.isSynthesizingSpeech, isFalse);
      expect(ttsProvider.textToSpeechProgress, isNull);
      expect(ttsProvider.textToSpeechError, isNull);
      expect(ttsProvider.textToSpeechResult?.samples, isNotEmpty);
      expect(ttsProvider.textToSpeechResult?.sampleRateHz, 24000);
      expect(
        mockEngine.mockBackend.lastTextToSpeechRequest?.text,
        'Hello from llamadart.',
      );
      expect(mockEngine.mockBackend.lastTextToSpeechRequest?.streamAudio, true);
      expect(ttsProvider.textToSpeechBufferedDuration, Duration.zero);
      expect(mockEngine.mockBackend.lastTextToSpeechRequest?.language, 'en');
      expect(
        mockEngine.mockBackend.lastTextToSpeechRequest?.speakerAudioBytes,
        [1, 2, 3],
      );
      expect(mockEngine.mockBackend.lastTextToSpeechRequest?.topK, 40);
      expect(mockEngine.mockBackend.lastTextToSpeechRequest?.topP, 0.95);
      expect(
        mockEngine.mockBackend.lastTextToSpeechRequest?.maxFrames,
        kIsWeb ? 96 : 512,
      );
    });

    test('TTS shows buffered audio while a streaming runtime generates and '
        'does not request streaming otherwise', () async {
      for (final streams in <bool>[true, false]) {
        final engine = MockLlamaEngine();
        engine.mockBackend
          ..textToSpeechStreams = streams
          ..textToSpeechResultCompleter =
              Completer<BackendTextToSpeechResult>();
        final ttsProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: MockSettingsService(),
          initialSettings: const ChatSettings(
            modelPath: 'qwen3-tts.gguf',
            mmprojPath: 'qwen3-tts-mmproj.gguf',
            modelSupportsTextToSpeech: true,
          ),
        );
        addTearDown(ttsProvider.dispose);
        await ttsProvider.loadModel();

        final completed = ttsProvider.synthesizeSpeech('Hello.');
        while (engine.mockBackend.lastTextToSpeechRequest == null) {
          await Future<void>.delayed(Duration.zero);
        }
        await Future<void>.delayed(Duration.zero);

        expect(
          engine.mockBackend.lastTextToSpeechRequest?.streamAudio,
          streams,
        );
        expect(
          ttsProvider.textToSpeechBufferedDuration,
          streams ? const Duration(microseconds: 166) : Duration.zero,
        );
        engine.mockBackend.textToSpeechResultCompleter!.complete(
          BackendTextToSpeechResult(
            samples: Float32List.fromList(const <double>[0, 0.25]),
            sampleRateHz: 24000,
            channelCount: 1,
            framesGenerated: 2,
            truncated: false,
          ),
        );
        expect(await completed, isTrue);
      }
    });

    test('TTS sends Min-P only when the loaded runtime supports it', () async {
      for (final supported in <bool>[false, true]) {
        final engine = MockLlamaEngine()
          ..loadedCapabilities = LlamaEngineCapabilities(
            isSupported: true,
            supportsMinP: supported,
          );
        final ttsProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: MockSettingsService(),
          initialSettings: const ChatSettings(
            modelPath: 'qwen3-tts.gguf',
            mmprojPath: 'qwen3-tts-mmproj.gguf',
            modelSupportsTextToSpeech: true,
            minP: 0.2,
          ),
        );
        addTearDown(ttsProvider.dispose);

        await ttsProvider.loadModel();
        expect(ttsProvider.minPSupported, supported);
        expect(ttsProvider.minP, 0.2);

        final completed = await ttsProvider.synthesizeSpeech('Hello.');

        expect(completed, isTrue);
        expect(
          engine.mockBackend.lastTextToSpeechRequest?.minP,
          supported ? 0.2 : 0.0,
        );
      }
    });

    test('Web TTS abort reports an actionable recovery message', () async {
      final ttsProvider = ChatProvider(
        chatService: mockChatService,
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(
          modelPath: 'qwen3-tts.gguf',
          mmprojPath: 'qwen3-tts-mmproj.gguf',
          modelSupportsTextToSpeech: true,
        ),
      );
      addTearDown(ttsProvider.dispose);
      await ttsProvider.loadModel();
      final resultCompleter = Completer<BackendTextToSpeechResult>();
      mockEngine.mockBackend.textToSpeechResultCompleter = resultCompleter;

      final pending = ttsProvider.synthesizeSpeech('Hello.');
      await Future<void>.delayed(Duration.zero);
      resultCompleter.completeError(Exception('Aborted().'));

      expect(await pending, isFalse);
      expect(
        ttsProvider.textToSpeechError,
        kIsWeb ? contains('Close other GPU-heavy tabs') : contains('Aborted()'),
      );
    });

    test(
      'new conversation cancels stale TTS without publishing its output',
      () async {
        final ttsProvider = ChatProvider(
          chatService: mockChatService,
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(
            modelPath: 'qwen3-tts.gguf',
            mmprojPath: 'qwen3-tts-mmproj.gguf',
            modelSupportsTextToSpeech: true,
          ),
        );
        addTearDown(ttsProvider.dispose);
        await ttsProvider.loadModel();
        final backendResult = BackendTextToSpeechResult(
          samples: Float32List.fromList(const <double>[0, 0.25, -0.25, 0]),
          sampleRateHz: 24000,
          channelCount: 1,
          framesGenerated: 2,
          truncated: false,
        );
        final resultCompleter = Completer<BackendTextToSpeechResult>();
        mockEngine.mockBackend.textToSpeechResultCompleter = resultCompleter;

        final pending = ttsProvider.synthesizeSpeech('Stale utterance.');
        await Future<void>.delayed(Duration.zero);
        expect(ttsProvider.isSynthesizingSpeech, isTrue);

        ttsProvider.createConversation();
        expect(mockEngine.mockBackend.textToSpeechCancelled, isTrue);
        expect(ttsProvider.isSynthesizingSpeech, isTrue);
        expect(ttsProvider.canSynthesizeSpeech, isFalse);
        expect(ttsProvider.textToSpeechResult, isNull);

        resultCompleter.complete(backendResult);
        expect(await pending, isFalse);
        expect(ttsProvider.isSynthesizingSpeech, isFalse);
        expect(ttsProvider.textToSpeechResult, isNull);
        expect(ttsProvider.textToSpeechError, isNull);
        expect(ttsProvider.isGenerating, isFalse);
      },
    );

    test('clearMmprojPath unloads active projector immediately', () async {
      final mmprojProvider = ChatProvider(
        chatService: mockChatService,
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(
          modelPath: 'test_model.gguf',
          mmprojPath: 'test-mmproj.gguf',
        ),
      );

      await mmprojProvider.loadModel();
      expect(mmprojProvider.isMmprojLoaded, isTrue);

      await mmprojProvider.clearMmprojPath();

      expect(mmprojProvider.hasConfiguredMmproj, isFalse);
      expect(mmprojProvider.isMmprojLoaded, isFalse);
      expect(mockEngine.unloadMultimodalProjectorCalls, 1);
    });

    group('media history after the projector changes', () {
      late MockLlamaEngine mediaEngine;
      late ChatProvider mediaProvider;

      setUp(() async {
        mediaEngine = MockLlamaEngine()..rejectMediaWithoutProjector = true;
        mediaProvider = ChatProvider(
          chatService: MockChatService(engine: mediaEngine),
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(
            modelPath: 'test_model.gguf',
            mmprojPath: 'test-mmproj.gguf',
          ),
        );
        addTearDown(mediaProvider.dispose);

        await mediaProvider.loadModel();
        expect(
          await mediaProvider.stageImageAttachment(
            Uint8List.fromList(const [1, 2, 3]),
          ),
          isTrue,
        );
        await mediaProvider.sendMessage('What is in this image?');
        expect(mediaProvider.messages.last.text, 'Hi there');
      });

      List<LlamaContentPart> sentParts() => mediaEngine.lastCreateMessages!
          .expand((message) => message.parts)
          .toList();

      test('keeps earlier images while the projector is loaded', () async {
        await mediaProvider.sendMessage('And the colors?');

        expect(mediaProvider.messages.last.text, 'Hi there');
        expect(sentParts().whereType<LlamaImageContent>(), hasLength(1));
      });

      test(
        'omits earlier images from engine history once the projector is cleared',
        () async {
          await mediaProvider.clearMmprojPath();
          await mediaProvider.sendMessage('And the colors?');

          expect(mediaProvider.messages.last.text, 'Hi there');
          expect(sentParts().whereType<LlamaImageContent>(), isEmpty);
          expect(
            sentParts().whereType<LlamaTextContent>().map((part) => part.text),
            contains(ChatSessionService.omittedImageMarker),
          );
          expect(
            mediaProvider.messages
                .firstWhere((message) => message.isUser)
                .parts!
                .whereType<LlamaImageContent>(),
            hasLength(1),
          );
        },
      );

      test(
        'restores earlier images once the projector is loaded manually again',
        () async {
          await mediaProvider.clearMmprojPath();
          mediaProvider.updateMmprojPath('test-mmproj.gguf');
          expect(await mediaProvider.loadConfiguredMmproj(), isTrue);
          await mediaProvider.sendMessage('And the colors?');

          expect(mediaProvider.messages.last.text, 'Hi there');
          expect(sentParts().whereType<LlamaImageContent>(), hasLength(1));
          expect(
            sentParts().whereType<LlamaTextContent>().map((part) => part.text),
            isNot(contains(ChatSessionService.omittedImageMarker)),
          );
        },
      );

      test('on-demand projector load keeps the in-flight session, so earlier '
          'images stay omitted until the next session restore', () async {
        await mediaProvider.clearMmprojPath();
        mediaProvider.updateMmprojPath('test-mmproj.gguf');
        expect(mediaProvider.isMmprojLoaded, isFalse);
        expect(
          await mediaProvider.stageImageAttachment(
            Uint8List.fromList(const [4, 5, 6]),
          ),
          isTrue,
        );

        await mediaProvider.sendMessage('And this one?');

        expect(mediaProvider.isMmprojLoaded, isTrue);
        expect(mediaProvider.messages.last.text, 'Hi there');
        expect(
          mediaProvider.messages.map((message) => message.text),
          contains('Multimodal projector loaded on demand.'),
        );
        expect(sentParts().whereType<LlamaImageContent>().single.bytes, const [
          4,
          5,
          6,
        ]);
        expect(
          sentParts().whereType<LlamaTextContent>().map((part) => part.text),
          contains(ChatSessionService.omittedImageMarker),
        );
      });

      test(
        'regenerate keeps earlier images while the projector is loaded',
        () async {
          await mediaProvider.sendMessage('And the colors?');
          expect(mediaProvider.canRegenerateLastResponse, isTrue);

          await mediaProvider.regenerateLastResponse();

          expect(mediaProvider.messages.last.text, 'Hi there');
          expect(sentParts().whereType<LlamaImageContent>(), hasLength(1));
        },
      );

      test(
        'model reload keeps earlier images while the projector is loaded',
        () async {
          await mediaProvider.loadModel();
          await mediaProvider.sendMessage('And the colors?');

          expect(mediaProvider.messages.last.text, 'Hi there');
          expect(sentParts().whereType<LlamaImageContent>(), hasLength(1));
        },
      );
    });

    test(
      'direct media runtimes keep supported audio in rebuilt history',
      () async {
        final directEngine = MockLlamaEngine()
          ..rejectMediaWithoutProjector = true;
        final directProvider = ChatProvider(
          chatService: MockChatService(engine: directEngine),
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(
            modelPath: 'gemma-4-E2B-it.litertlm',
            directMediaInput: true,
            modelSupportsAudio: true,
          ),
        );
        addTearDown(directProvider.dispose);
        await directProvider.loadModel();
        expect(
          directProvider.stageAudioAttachment(Uint8List.fromList(const [9, 9])),
          isTrue,
        );
        await directProvider.sendMessage('What is said?');

        await directProvider.loadModel();
        await directProvider.sendMessage('Summarize it');

        final sent = directEngine.lastCreateMessages!
            .expand((message) => message.parts)
            .toList();
        expect(sent.whereType<LlamaAudioContent>(), hasLength(1));
        expect(
          sent.whereType<LlamaTextContent>().map((part) => part.text),
          isNot(contains(ChatSessionService.omittedAudioMarker)),
        );
      },
    );

    test('manual projector load stops an in-flight reply before replacing the '
        'session', () async {
      final gatedEngine = _GatedCreateEngine();
      final gatedProvider = ChatProvider(
        chatService: MockChatService(engine: gatedEngine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );
      addTearDown(gatedProvider.dispose);
      await gatedProvider.loadModel();
      gatedProvider.updateMmprojPath('test-mmproj.gguf');

      final release = Completer<void>();
      gatedEngine.release = release;
      final send = gatedProvider.sendMessage('hello');
      await gatedEngine.firstChunkSent.future;
      expect(gatedProvider.isGenerating, isTrue);

      expect(await gatedProvider.loadConfiguredMmproj(), isTrue);
      expect(gatedProvider.isGenerating, isFalse);
      final stoppedReplyText = gatedProvider.messages
          .lastWhere((message) => !message.isUser && !message.isInfo)
          .text;
      release.complete();
      await send;

      expect(gatedProvider.messages.last.text, 'Multimodal projector loaded.');
      expect(
        gatedProvider.messages.where(
          (message) => message.text.contains('complete answer'),
        ),
        isEmpty,
      );

      await gatedProvider.sendMessage('again');
      expect(gatedProvider.messages.last.text, 'Hi there');
      expect(
        gatedEngine.lastCreateMessages!
            .where((message) => message.role == LlamaChatRole.assistant)
            .map((message) => message.content),
        [stoppedReplyText],
      );
    });

    test(
      'surfaces unsupported-option errors instead of reload advice',
      () async {
        final unsupportedProvider = ChatProvider(
          chatService: MockChatService(
            engine: _FailingCreateEngine(
              LlamaUnsupportedException(
                'Image and audio input require a loaded multimodal projector.',
              ),
            ),
          ),
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
        );
        addTearDown(unsupportedProvider.dispose);

        await unsupportedProvider.loadModel();
        await unsupportedProvider.sendMessage('Hello');

        final errorMessage = unsupportedProvider.messages.last;
        expect(errorMessage.isInfo, isTrue);
        expect(
          errorMessage.text,
          'Image and audio input require a loaded multimodal projector.',
        );
      },
    );

    test(
      'Gemma projector audio warning requires declared audio capability',
      () async {
        for (final declaresAudio in [false, true]) {
          final gemmaProvider = ChatProvider(
            chatService: MockChatService(engine: MockLlamaEngine()),
            settingsService: mockSettingsService,
            initialSettings: ChatSettings(
              modelPath: 'gemma-4-test.gguf',
              mmprojPath: 'gemma-4-mmproj.gguf',
              modelSupportsVision: true,
              modelSupportsAudio: declaresAudio,
            ),
          );
          addTearDown(gemmaProvider.dispose);

          await gemmaProvider.loadModel();

          expect(
            gemmaProvider.messages.any(
              (message) => message.text.contains(
                'Gemma 4 GGUF projector currently exposes vision only',
              ),
            ),
            declaresAudio,
          );
        }
      },
    );

    test('loadModel failure', () async {
      final failingProvider = ChatProvider(
        chatService: mockChatService,
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: ""),
      );

      await failingProvider.loadModel();

      expect(failingProvider.isLoaded, isFalse);
      expect(failingProvider.error, isNotNull);
    });

    test('sends Min-P only when the loaded runtime supports it', () async {
      for (final supported in <bool>[false, true]) {
        final engine = MockLlamaEngine()
          ..loadedCapabilities = LlamaEngineCapabilities(
            isSupported: true,
            supportsMinP: supported,
          );
        final minPProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: MockSettingsService(),
          initialSettings: const ChatSettings(
            modelPath: 'test_model.gguf',
            minP: 0.2,
          ),
        );
        addTearDown(minPProvider.dispose);
        expect(minPProvider.minPSupported, isFalse);

        await minPProvider.loadModel();
        await minPProvider.sendMessage('Hello');

        expect(minPProvider.minPSupported, supported);
        expect(engine.lastCreateParams?.minP, supported ? 0.2 : 0.0);

        await minPProvider.unloadModel();
        expect(minPProvider.minPSupported, isFalse);
      }
    });

    test('sendMessage updates token count', () async {
      await provider.loadModel();
      expect(provider.currentTokens, 0);

      await provider.sendMessage("Hello");

      // MockEngine returns 5 for prompt tokens, and yields 1 response token (which we count as 1 increment)
      // Total expected: 5 (prompt) + 8 (generated tokens from mock backend yield) = 13
      // Wait, let's look at MockLlamaBackend:
      // yield [72, 105, 32, 116, 104, 101, 114, 101]; // "Hi there"
      // That's one yield. Our current implementation increments _currentTokens for each YIELD in the stream.
      // MockLlamaEngine.create yields once. So 1 generated token.
      // ChatProvider _currentTokens only tracks generated tokens.
      expect(provider.currentTokens, 1);
    });

    test('empty generation does not leave a ghost assistant row', () async {
      final emptyEngine = MockLlamaEngine()..createChunkContents = const [];
      final emptyProvider = ChatProvider(
        chatService: MockChatService(engine: emptyEngine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );
      addTearDown(emptyProvider.dispose);

      await emptyProvider.loadModel();
      await emptyProvider.sendMessage('Hello');

      expect(
        emptyProvider.messages.where((message) => message.isUser),
        hasLength(1),
      );
      expect(
        emptyProvider.messages.where(
          (message) => !message.isUser && !message.isInfo,
        ),
        isEmpty,
      );
    });

    test('generation errors do not expose backend exception details', () async {
      final failingProvider = ChatProvider(
        chatService: MockChatService(
          engine: _FailingCreateEngine(
            Exception(
              'Request failed for '
              'https://example.com/model.gguf?token=secret#signed-fragment',
            ),
          ),
        ),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );
      addTearDown(failingProvider.dispose);

      await failingProvider.loadModel();
      await failingProvider.sendMessage('Hello');

      final errorMessage = failingProvider.messages.last;
      expect(errorMessage.isInfo, isTrue);
      expect(failingProvider.canRegenerateLastResponse, isFalse);
      expect(
        errorMessage.text,
        'Generation failed before a usable response was produced. '
        'Reload the model and retry; if it continues, check backend diagnostics.',
      );
      expect(errorMessage.text, isNot(contains('example.com')));
      expect(errorMessage.text, isNot(contains('token=secret')));
      expect(errorMessage.text, isNot(contains('signed-fragment')));
    });

    group('media load diagnostics', () {
      const cases = [
        (
          'audio decode failure',
          'Could not decode audio part 0. Provide a valid audio input in a '
              'format supported by this projector.',
          true,
        ),
        (
          'image decode failure in a turn with audio',
          'Could not decode image part 1. Provide a valid image input in a '
              'format supported by this projector.',
          false,
        ),
        (
          'missing file',
          'The audio file was not found (part 0). Check the file path and try '
              'again.',
          false,
        ),
        (
          'unreadable file',
          'The audio file could not be read (part 0). Check that it is a '
              'readable file and try again.',
          false,
        ),
        (
          'empty file',
          'The audio file is empty (part 0). Provide a non-empty audio file.',
          false,
        ),
        (
          'allocation failure',
          'Could not allocate or read 4294967296 bytes for audio part 0. '
              'Try a smaller audio file.',
          false,
        ),
        (
          'short read',
          'The audio file ended before all its bytes could be read (part 0). '
              'Finish writing the file before retrying.',
          false,
        ),
      ];

      for (final (name, diagnostic, hasConversionHint) in cases) {
        test('shows the library message for $name', () async {
          final mediaProvider = ChatProvider(
            chatService: MockChatService(
              engine: _FailingCreateEngine(LlamaInferenceException(diagnostic)),
            ),
            settingsService: mockSettingsService,
            initialSettings: const ChatSettings(
              modelPath: 'test_model.gguf',
              mmprojPath: 'test-mmproj.gguf',
              modelSupportsAudio: true,
            ),
          );
          addTearDown(mediaProvider.dispose);

          await mediaProvider.loadModel();
          expect(mediaProvider.stageAudioAttachment(Uint8List(1)), isTrue);
          expect(
            await mediaProvider.stageImageAttachment(Uint8List(1)),
            isTrue,
          );
          await mediaProvider.sendMessage('Describe the attachments');

          final message = mediaProvider.messages.last;
          expect(message.isInfo, isTrue);
          if (hasConversionHint) {
            expect(message.text, startsWith(diagnostic));
            expect(message.text, contains('`.m4a`'));
            expect(message.text, contains('Try converting the clip to `.wav`'));
          } else {
            expect(message.text, diagnostic);
          }
          expect(message.text, isNot(contains('Reload the model')));
        });
      }
    });

    test(
      'web remote load prefetches .litertlm models before runtime load',
      () async {
        final webEngine = MockLlamaEngine();
        final modelService = _RecordingModelService();
        final webProvider = ChatProvider(
          chatService: ChatService(engine: webEngine),
          settingsService: mockSettingsService,
          modelService: modelService,
          enableWebModelPrefetch: true,
          initialSettings: const ChatSettings(
            modelPath:
                'https://example.com/models/gemma-4-E2B-it-web.litertlm?download=true',
          ),
        );
        addTearDown(webProvider.dispose);

        await webProvider.loadModel();

        // LiteRT-LM web can consume cached browser bytes as a Blob, so the app
        // should prefetch once and let the backend initialize from CacheStorage.
        expect(modelService.downloadCalls, 1);
        expect(webEngine.lastLoadedModelUrl, webProvider.settings.modelPath);
        expect(webProvider.isLoaded, isTrue);
        expect(webProvider.error, isNull);
      },
    );

    test(
      'sendMessage swallows unsupported getTokenCount without an error bubble',
      () async {
        // The web LiteRT-LM backend exposes no tokenizer, so the post-reply
        // getTokenCount throws. That must not surface as a chat bubble,
        // whether the backend raises LlamaUnsupportedException or the raw
        // UnsupportedError.
        for (final error in <Object>[
          LlamaUnsupportedException('no tokenizer'),
          UnsupportedError('no tokenizer'),
        ]) {
          final tokenlessProvider = ChatProvider(
            chatService: MockChatService(engine: _TokenizerlessEngine(error)),
            settingsService: mockSettingsService,
            initialSettings: const ChatSettings(
              modelPath: 'test_model.litertlm',
            ),
          );
          addTearDown(tokenlessProvider.dispose);

          await tokenlessProvider.loadModel();
          await tokenlessProvider.sendMessage('Hello');

          expect(
            tokenlessProvider.messages.any(
              (m) => m.text.contains('Tokenization is not supported'),
            ),
            isFalse,
            reason:
                'unsupported tokenization must not become a bubble ($error)',
          );
          expect(
            tokenlessProvider.messages.any((m) => m.text.startsWith('Error:')),
            isFalse,
          );
          final assistant = tokenlessProvider.messages
              .where((m) => !m.isUser && !m.isInfo)
              .last;
          expect(assistant.text, 'Hi there');
          expect(assistant.tokenCount, greaterThan(0));
        }
      },
    );

    test('sendMessage uses terminal usage for request metrics', () async {
      addTearDown(provider.dispose);
      mockEngine
        ..createUsage = const LlamaGenerationUsage(
          promptTokens: 26,
          cachedPromptTokens: 0,
          completionTokens: 12,
          timeToFirstToken: Duration(milliseconds: 250),
          duration: Duration(milliseconds: 1000),
        )
        ..performanceContext = const BackendPerfContextData(
          loadMs: 0,
          promptEvalMs: 500,
          evalMs: 3000,
          sampleMs: 0,
          promptEvalTokens: 32,
          evalTokens: 36,
          sampleCount: 36,
          reusedGraphs: 0,
        );

      await provider.loadModel();
      await provider.sendMessage('Hello');

      expect(provider.currentTokens, 12);
      expect(provider.messages.last.generatedTokenCount, 12);
      expect(provider.lastPromptTokens, 26);
      expect(provider.lastCachedPromptTokens, 0);
      expect(provider.lastCompletionTokens, 12);
      expect(provider.lastFirstTokenLatencyMs, 250);
      expect(provider.lastGenerationLatencyMs, 1000);
      expect(provider.lastTokensPerSecond, closeTo(12, 0.001));
      expect(provider.lastDecodeTokensPerSecond, closeTo(16, 0.001));

      mockEngine.createUsage = const LlamaGenerationUsage(
        promptTokens: 30,
        completionTokens: 0,
      );
      await provider.sendMessage('Again');

      expect(provider.currentTokens, 12);
      expect(provider.messages.last.generatedTokenCount, 0);
      expect(provider.lastPromptTokens, 30);
      expect(provider.lastCachedPromptTokens, isNull);
      expect(provider.lastCompletionTokens, 0);
      expect(provider.lastFirstTokenLatencyMs, isNull);
      expect(provider.lastGenerationLatencyMs, isNull);
      expect(provider.lastTokensPerSecond, isNull);
      expect(provider.lastDecodeTokensPerSecond, isNull);
    });

    test('sendMessage prefers native perf token counts for metrics', () async {
      final perfEngine = MockLlamaEngine()
        ..performanceContext = const BackendPerfContextData(
          loadMs: 0,
          promptEvalMs: 250,
          evalMs: 2000,
          sampleMs: 0,
          promptEvalTokens: 26,
          evalTokens: 32,
          sampleCount: 32,
          reusedGraphs: 0,
        );
      final perfProvider = ChatProvider(
        chatService: MockChatService(engine: perfEngine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.litertlm'),
      );

      await perfProvider.loadModel();
      await perfProvider.sendMessage('Hello');

      expect(perfProvider.currentTokens, 32);
      expect(perfProvider.lastPromptTokens, isNull);
      expect(perfProvider.lastCachedPromptTokens, isNull);
      expect(perfProvider.lastCompletionTokens, 32);
      expect(perfProvider.lastNativePromptEvalTokens, 26);
      expect(perfProvider.lastNativeEvalTokens, 32);
      expect(perfProvider.lastDecodeTokensPerSecond, closeTo(16, 0.001));
    });

    test(
      'sendMessage corrects chunk overcount with native token count',
      () async {
        final perfEngine = MockLlamaEngine()
          ..createChunkContents = const ['A', 'B', 'C', 'D']
          ..performanceContext = const BackendPerfContextData(
            loadMs: 0,
            promptEvalMs: 250,
            evalMs: 1000,
            sampleMs: 0,
            promptEvalTokens: 8,
            evalTokens: 2,
            sampleCount: 2,
            reusedGraphs: 0,
          );
        final perfProvider = ChatProvider(
          chatService: MockChatService(engine: perfEngine),
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(modelPath: 'test_model.litertlm'),
        );

        await perfProvider.loadModel();
        await perfProvider.sendMessage('Hello');

        expect(perfProvider.currentTokens, 2);
        expect(perfProvider.lastNativeEvalTokens, 2);
        expect(perfProvider.lastDecodeTokensPerSecond, closeTo(2, 0.001));
      },
    );

    test('normalizes generic JSON response envelope for display', () async {
      final jsonEngine = _JsonResponseEngine();
      final jsonProvider = ChatProvider(
        chatService: MockChatService(engine: jsonEngine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );

      await jsonProvider.loadModel();
      await jsonProvider.sendMessage('hello');

      final assistant = jsonProvider.messages
          .where((m) => !m.isUser && !m.isInfo)
          .last;
      expect(assistant.text, equals('Hello from JSON envelope.'));
      expect(assistant.debugBadges, contains('fmt:generic'));
      expect(assistant.debugBadges, contains('think:none'));
    });

    test('extracts think tags into dedicated thinking content', () async {
      final thinkingEngine = _ThinkTaggedResponseEngine();
      final thinkingProvider = ChatProvider(
        chatService: MockChatService(engine: thinkingEngine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );

      await thinkingProvider.loadModel();
      thinkingProvider.updateThinkingEnabled(true);
      await thinkingProvider.sendMessage('reason briefly');

      final assistant = thinkingProvider.messages
          .where((m) => !m.isUser && !m.isInfo)
          .last;
      expect(assistant.text, equals('Final answer.'));
      expect(assistant.thinkingText, equals('plan first'));
      expect(assistant.debugBadges, contains('think:tag-parse'));
    });

    test('extracts Ministral-style plain reasoning fallback', () async {
      final engine = _MinistralPlainReasoningEngine();
      final providerWithFallback = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );

      await providerWithFallback.loadModel();
      providerWithFallback.updateToolsEnabled(true);
      providerWithFallback.updateThinkingEnabled(true);
      await providerWithFallback.sendMessage('hi');

      final assistant = providerWithFallback.messages
          .where((m) => !m.isUser && !m.isInfo)
          .last;
      expect(assistant.thinkingText, contains('user has greeted me'));
      expect(assistant.text, equals('Hello! How can I help you today?'));
      expect(assistant.debugBadges, contains('think:parse'));
    });

    test('passes user-declared tools into generation when enabled', () async {
      final captureEngine = _ToolCaptureEngine();
      final customProvider = ChatProvider(
        chatService: MockChatService(engine: captureEngine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );

      await customProvider.loadModel();
      final saved = customProvider.updateToolDeclarations('''
[
  {
    "name": "lookup_city",
    "description": "Lookup city info",
    "parameters": {
      "type": "object",
      "properties": {
        "city": {"type": "string"}
      },
      "required": ["city"]
    }
  }
]
''');
      expect(saved, isTrue);
      customProvider.updateToolsEnabled(true);

      await customProvider.sendMessage('find seoul');

      expect(captureEngine.createCallCount, 1);
      expect(captureEngine.lastToolChoice, ToolChoice.auto);
      expect(captureEngine.lastTools, isNotNull);
      expect(captureEngine.lastTools, hasLength(1));
      expect(captureEngine.lastTools!.first.name, 'lookup_city');
    });

    test('parses a streamed tool call and runs one continuation', () async {
      final engine = _SinglePassToolCallEngine();
      final singlePassProvider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );

      await singlePassProvider.loadModel();
      singlePassProvider.updateToolsEnabled(true);
      singlePassProvider.resetToolDeclarations();

      await singlePassProvider.sendMessage('what time is it?');

      expect(engine.createCallCount, 2);
      final toolCallMessage = singlePassProvider.messages.firstWhere(
        (m) => m.isToolCall,
      );
      expect(
        toolCallMessage.parts?.whereType<LlamaToolCallContent>().length,
        equals(1),
      );
      expect(
        toolCallMessage.parts?.whereType<LlamaToolResultContent>().length,
        equals(1),
      );
      expect(singlePassProvider.messages.last.text, 'It is sunny in Seoul.');
    });

    test('does not run the tool calls of a reply cut off at the token '
        'limit', () async {
      final engine = _SinglePassToolCallEngine(callFinishReason: 'length');
      final cutOffProvider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );

      await cutOffProvider.loadModel();
      cutOffProvider.updateToolsEnabled(true);
      cutOffProvider.resetToolDeclarations();

      await cutOffProvider.sendMessage('what time is it?');

      expect(engine.createCallCount, 1);
      expect(
        cutOffProvider.messages.expand(
          (m) => m.parts?.whereType<LlamaToolResultContent>() ?? const [],
        ),
        isEmpty,
      );
      expect(
        cutOffProvider.messages.last.text,
        allOf(
          contains('reached the token limit, so its tool calls were not run'),
          contains('Raise Max generated tokens'),
          contains('start a new chat if the context is full'),
        ),
      );
    });

    for (final (name, template, callText)
        in <(String, String, String Function(String))>[
          (
            'Inkling',
            '<|message_user|><|content_image|>',
            (city) =>
                '<|message_model|>getWeather<|content_invoke_tool_json|>'
                '{"name":"getWeather","args":{"city":"$city"}}<|end_message|>',
          ),
          (
            'Qwen3-Coder',
            '<tool_call><function><function=x><parameters><parameter=y>',
            (city) =>
                '<tool_call>\n<function=getWeather>\n'
                '<parameter=city>\n$city\n</parameter>\n</function>\n'
                '</tool_call>\n',
          ),
          (
            'Ling 3',
            '<role>ASSISTANT</role><arg_key>',
            (city) =>
                '<tool_call>getWeather\n<arg_key>city</arg_key>\n'
                '<arg_value>$city</arg_value>\n</tool_call>',
          ),
        ]) {
      test('continues with one call from a two-call $name reply', () async {
        final engine = _TwoCallTextEngine(
          chatTemplateSource: template,
          callText: callText,
        );
        final customProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
        );

        await customProvider.loadModel();
        customProvider.updateToolsEnabled(true);
        customProvider.resetToolDeclarations();

        await customProvider.sendMessage('weather in london and paris');

        final assistant = customProvider.messages.firstWhere(
          (m) => m.isToolCall,
        );
        final toolCalls = assistant.parts!
            .whereType<LlamaToolCallContent>()
            .toList(growable: false);
        expect(toolCalls, hasLength(1));
        expect(toolCalls.single.arguments, equals({'city': 'London'}));
        expect(
          assistant.parts!.whereType<LlamaToolResultContent>(),
          hasLength(1),
        );
        expect(engine.createCallCount, 2);
      });
    }

    test(
      'parses FunctionGemma tool-call text into structured tool parts',
      () async {
        final engine = _FunctionGemmaRawCallTextEngine();
        final customProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
        );

        await customProvider.loadModel();
        customProvider.updateToolsEnabled(true);
        customProvider.resetToolDeclarations();

        await customProvider.sendMessage('weather in london');

        final assistant = customProvider.messages.firstWhere(
          (m) => m.isToolCall,
        );
        final toolCalls =
            assistant.parts?.whereType<LlamaToolCallContent>().toList(
              growable: false,
            ) ??
            const <LlamaToolCallContent>[];
        expect(toolCalls, hasLength(1));
        expect(toolCalls.first.name, equals('getWeather'));
        expect(toolCalls.first.arguments, equals({'city': 'London'}));

        final results =
            assistant.parts?.whereType<LlamaToolResultContent>().toList(
              growable: false,
            ) ??
            const <LlamaToolResultContent>[];
        expect(results, hasLength(1));
        expect(
          (results.first.result as Map<String, Object?>)['city'],
          equals('London'),
        );
        expect(engine.createCallCount, 2);
        expect(
          customProvider.messages.last.text,
          equals('London is showing the simulated forecast.'),
        );
      },
    );

    test('rejects invalid tool declaration payload', () async {
      final result = provider.updateToolDeclarations('{"name":"bad"}');

      expect(result, isFalse);
      expect(provider.toolDeclarationsError, isNotNull);
      expect(provider.declaredToolCount, 0);
    });

    test('rejects non-string nested parameter description', () async {
      final result = provider.updateToolDeclarations('''
[
  {
    "name": "bad_nested_description",
    "parameters": {
      "type": "object",
      "properties": {
        "city": {
          "type": "string",
          "description": 1
        }
      }
    }
  }
]
''');

      expect(result, isFalse);
      expect(provider.toolDeclarationsError, isNotNull);
      expect(provider.toolDeclarationsError, contains('description'));
      expect(provider.declaredToolCount, 0);
    });

    test('invalid declarations in initial settings do not crash provider', () {
      final invalidSettingsProvider = ChatProvider(
        chatService: mockChatService,
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(
          modelPath: 'test_model.gguf',
          toolDeclarations:
              '[{"name":"x","parameters":{"type":"object","properties":{"a":{"type":"string","description":1}}}}]',
        ),
      );

      expect(invalidSettingsProvider.toolDeclarationsError, isNotNull);
      expect(invalidSettingsProvider.declaredToolCount, 0);
    });

    test('clearConversation resets tokens', () async {
      await provider.loadModel();
      await provider.sendMessage("Hello");
      expect(provider.currentTokens, greaterThan(0));

      provider.clearConversation();

      expect(provider.currentTokens, 0);
    });

    test('regenerate replaces the latest assistant response', () async {
      await provider.loadModel();
      mockEngine.createChunkContents = const ['First response'];
      await provider.sendMessage('Hello');

      expect(provider.canRegenerateLastResponse, isTrue);
      expect(mockEngine.createCalls, 1);
      expect(
        provider.messages.where((message) => message.isUser),
        hasLength(1),
      );
      final firstGenerationTokens = provider.currentTokens;
      expect(provider.messages.last.generatedTokenCount, firstGenerationTokens);

      mockEngine.createChunkContents = const ['Replacement response'];
      await provider.regenerateLastResponse();

      expect(mockEngine.createCalls, 2);
      expect(
        provider.messages.where((message) => message.isUser),
        hasLength(1),
      );
      expect(provider.messages.last.text, 'Replacement response');
      expect(provider.canRegenerateLastResponse, isTrue);
      expect(provider.currentTokens, firstGenerationTokens);
    });

    test('delete last conversation resets to a fresh one', () async {
      final initialId = provider.activeConversationId;

      await provider.deleteConversation(initialId);

      expect(provider.conversations.length, 1);
      expect(provider.activeConversationId, isNot(initialId));
      expect(provider.messages, isEmpty);
    });

    for (final output in ['<think>plan</think>answer', '<think>plan</think>']) {
      test(
        'LiteRT Web restores a conversation with generated reasoning: $output',
        () async {
          installLiteRtWebRuntimeFake();
          addTearDown(restoreLiteRtWebRuntime);
          liteRtWebFakeOutput = output;
          const settings = ChatSettings(
            modelPath: 'https://example.com/model.litertlm',
            thinkingEnabled: true,
            preferredBackend: GpuBackend.cpu,
            gpuLayers: 0,
          );
          final restoredProvider = ChatProvider(
            chatService: ChatService(),
            settingsService: MockSettingsService()..settings = settings,
            initialSettings: settings,
            enableWebModelPrefetch: false,
          );
          addTearDown(restoredProvider.dispose);
          await restoredProvider.loadModel();
          expect(
            restoredProvider.isLoaded,
            isTrue,
            reason: restoredProvider.error,
          );
          await restoredProvider.sendMessage('hello');
          expect(restoredProvider.error, isNull);
          expect(
            restoredProvider.messages.last.parts
                ?.whereType<LlamaThinkingContent>()
                .single
                .thinking,
            'plan',
          );
          final original = restoredProvider.activeConversationId;
          restoredProvider.createConversation();
          await restoredProvider.switchConversation(original);
          liteRtWebFakeOutput = 'next answer';
          await restoredProvider.sendMessage('next');
          expect(restoredProvider.error, isNull);
          expect(restoredProvider.messages.last.text, 'next answer');
          final previous = restoredProvider.messages
              .where((message) => !message.isUser && !message.isInfo)
              .first;
          expect(
            previous.parts?.whereType<LlamaThinkingContent>().single.thinking,
            'plan',
          );
        },
        skip: !kIsWeb,
      );
    }

    test('default ChatService explicitly opts into Web text history', () async {
      installLiteRtWebRuntimeFake();
      addTearDown(restoreLiteRtWebRuntime);
      final service = ChatService();
      addTearDown(service.dispose);
      await service.init(
        const ChatSettings(
          modelPath: 'https://example.com/model.litertlm',
          gpuLayers: 0,
          preferredBackend: GpuBackend.cpu,
        ),
        eagerLoadMultimodalProjector: false,
        eagerWarmUpLiteRtLmRuntime: false,
      );
      expect((await service.engine.capabilities).supportsMultiTurnChat, isTrue);
      final session = ChatSession(service.engine, systemPrompt: 'Be terse.');
      expect(
        (await session.send(
          'hi',
          params: const GenerationParams(maxTokens: 1),
        )).text,
        'ok',
      );
    }, skip: !kIsWeb);

    for (final (name, legacy, readsThinking) in [
      ('text history', false, true),
      ('legacy chat', true, true),
      ('older preload', false, false),
    ]) {
      test('LiteRT Web thinking controls with $name', () async {
        installLiteRtWebRuntimeFake();
        addTearDown(restoreLiteRtWebRuntime);
        liteRtWebFakeReadsThinking = readsThinking;
        const settings = ChatSettings(
          modelPath: 'https://example.com/model.litertlm',
          gpuLayers: 0,
          preferredBackend: GpuBackend.cpu,
          thinkingEnabled: false,
          thinkingBudgetTokens: 256,
        );
        final customProvider = ChatProvider(
          chatService: legacy
              ? ChatService(engine: LlamaEngine(LlamaBackend()))
              : ChatService(),
          settingsService: MockSettingsService()..settings = settings,
          initialSettings: settings,
          enableWebModelPrefetch: false,
        );
        addTearDown(customProvider.dispose);
        await customProvider.loadModel();
        expect(customProvider.error, isNull);
        final supportsThinkingOff = !legacy && readsThinking;
        expect(customProvider.thinkingControlsSupported, supportsThinkingOff);
        expect(customProvider.thinkingBudgetSupported, isFalse);
        expect(customProvider.settings.thinkingEnabled, isFalse);
        expect(customProvider.settings.thinkingBudgetTokens, 256);
        liteRtWebFakeThinkingRequests.clear();

        if (!supportsThinkingOff) {
          liteRtWebFakeOutput = '<think>plan</think>ok';
        }
        await customProvider.sendMessage('hello');
        expect(liteRtWebFakeThinkingRequests, [
          supportsThinkingOff ? false : null,
        ]);
        expect(customProvider.messages.last.text, 'ok');
        if (!supportsThinkingOff) {
          expect(customProvider.messages.last.thinkingText, 'plan');
        }

        if (supportsThinkingOff) {
          liteRtWebFakeReadsThinking = false;
          await customProvider.sendMessage('follow-up');
          expect(liteRtWebFakeThinkingRequests, [false]);
          expect(customProvider.messages.last.isInfo, isTrue);
          expect(
            customProvider.messages.last.text,
            contains('runtime did not read thinkingConfig.enableThinking'),
          );
          customProvider.updateThinkingEnabled(true);
          await customProvider.sendMessage('retry with defaults');
          expect(liteRtWebFakeThinkingRequests, [false, null]);
          expect(customProvider.messages.last.text, 'ok');
        }
      }, skip: !kIsWeb);
    }

    test('native LiteRT preserves explicit thinking controls', () async {
      final engine = _ThinkingControlCaptureEngine()
        ..loadedCapabilities = const LlamaEngineCapabilities(
          isSupported: true,
          runtime: LlamaRuntime.liteRtLm,
          supportsMultiTurnChat: true,
          supportsThinkingBudget: true,
        );
      final customProvider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'model.litertlm'),
      );
      addTearDown(customProvider.dispose);
      await customProvider.loadModel();
      expect(customProvider.thinkingControlsSupported, isTrue);
      customProvider.updateThinkingEnabled(false);
      customProvider.updateThinkingBudgetTokens(256);
      await customProvider.sendMessage('hello');
      expect(engine.lastEnableThinking, isFalse);
      expect(engine.lastTemplateKwargs?['enable_thinking'], isFalse);
      expect(engine.lastTemplateKwargs?['thinking_budget'], 256);
    }, skip: kIsWeb);

    test('LiteRT warmup uses model-default thinking only on Web', () async {
      final engine = _ThinkingControlCaptureEngine()
        ..loadedCapabilities = const LlamaEngineCapabilities(
          isSupported: true,
          runtime: LlamaRuntime.liteRtLm,
          supportsMultiTurnChat: true,
        );
      final service = ChatService(engine: engine);
      addTearDown(service.dispose);
      await service.init(
        const ChatSettings(
          modelPath: 'https://example.com/model.litertlm',
          maxTokens: 1,
        ),
      );
      expect(engine.lastEnableThinking, kIsWeb);
      expect(engine.lastTemplateKwargs, isNull);
    });

    test('passes thinking controls to generation call', () async {
      final engine = _ThinkingControlCaptureEngine();
      final customProvider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
      );

      await customProvider.loadModel();
      customProvider.updateThinkingEnabled(false);
      customProvider.updateThinkingBudgetTokens(256);

      await customProvider.sendMessage('hello');

      expect(engine.lastEnableThinking, isFalse);
      expect(engine.lastTemplateKwargs?['enable_thinking'], isFalse);
      expect(engine.lastTemplateKwargs?['thinking_budget'], 256);
      expect(engine.lastTemplateKwargs?['reasoning_budget'], 256);
    });

    test(
      'shows multimodal context overflow guidance on prompt eval failure',
      () async {
        final engine = _FailingCreateEngine(
          Exception(
            'Multimodal prompt evaluation failed: 1. '
            'The active context window may be too small for this image and conversation history.',
          ),
        );
        final customProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(modelPath: 'test_model.gguf'),
        );

        await customProvider.loadModel();
        await customProvider.sendMessage('hi');

        final infoMessage = customProvider.messages.where((m) => m.isInfo).last;
        expect(
          infoMessage.text,
          contains('exceeded the active context window'),
        );
        expect(
          customProvider.messages.any(
            (message) => !message.isUser && message.text.trim() == '...',
          ),
          isFalse,
        );
      },
    );

    test('updateSettings', () {
      provider.updateTemperature(0.5);
      expect(provider.settings.temperature, 0.5);

      provider.updateTopK(20);
      expect(provider.settings.topK, 20);

      provider.updateBatchSize(256);
      provider.updateMicroBatchSize(64);
      expect(provider.settings.batchSize, 256);
      expect(provider.settings.microBatchSize, 64);

      provider.updateBatchSize(32);
      expect(provider.settings.batchSize, 32);
      expect(provider.settings.microBatchSize, 32);

      provider.updateLogLevel(LlamaLogLevel.info);
      expect(provider.settings.logLevel, LlamaLogLevel.info);

      provider.updateNativeLogLevel(LlamaLogLevel.warn);
      expect(provider.settings.nativeLogLevel, LlamaLogLevel.warn);
    });

    test('Max enables Auto tuning and a manual layer disables it', () {
      provider.updateGpuLayers(99);
      expect(provider.settings.autoTuneModelParams, isTrue);

      provider.updateGpuLayers(48);
      expect(provider.settings.autoTuneModelParams, isFalse);
    });

    test('updateContextSize supports auto mode', () {
      provider.updateContextSize(0);
      expect(provider.settings.contextSize, 0);

      provider.updateContextSize(256);
      expect(provider.settings.contextSize, 512);
    });

    test('switching backend updates preference without model reload', () async {
      provider.updateGpuLayers(48);
      expect(provider.settings.gpuLayers, 48);
      final backendBeforeChange = provider.activeBackend;

      await provider.updatePreferredBackend(GpuBackend.cpu);

      expect(provider.settings.preferredBackend, GpuBackend.cpu);
      expect(provider.settings.gpuLayers, 48);
      expect(provider.activeBackend, backendBeforeChange);

      await provider.updatePreferredBackend(GpuBackend.auto);

      expect(provider.settings.preferredBackend, GpuBackend.auto);
      expect(provider.settings.gpuLayers, 48);
      expect(provider.activeBackend, backendBeforeChange);
    });

    test(
      'switching from zero-layer CPU to auto restores GPU offload',
      () async {
        provider.updateGpuLayers(0);
        await provider.updatePreferredBackend(GpuBackend.cpu);
        final backendBeforeChange = provider.activeBackend;

        await provider.updatePreferredBackend(GpuBackend.auto);

        expect(provider.settings.preferredBackend, GpuBackend.auto);
        expect(provider.settings.gpuLayers, 99);
        expect(provider.activeBackend, backendBeforeChange);
        expect(
          provider.messages.last.text,
          contains('GPU offload restored to Max'),
        );
      },
    );

    test('applyModelPreset updates generation and tool settings', () {
      const model = DownloadableModel(
        name: 'Preset model',
        description: 'Preset test model',
        url: 'https://example.com/model.gguf',
        filename: 'model.gguf',
        sizeBytes: 1,
        supportsToolCalling: true,
        preset: ModelPreset(
          temperature: 0.1,
          topK: 12,
          topP: 0.8,
          contextSize: 8192,
          maxTokens: 512,
          gpuLayers: 99,
        ),
      );

      provider.applyModelPreset(model);

      expect(provider.settings.temperature, 0.1);
      expect(provider.settings.topK, 12);
      expect(provider.settings.topP, 0.8);
      expect(provider.settings.contextSize, 8192);
      expect(provider.settings.maxTokens, 512);
      expect(provider.settings.gpuLayers, 99);
      expect(provider.settings.autoTuneModelParams, isTrue);
      expect(provider.settings.modelBytesHint, model.sizeBytes);
      expect(provider.settings.toolsEnabled, isFalse);
    });

    test('persisted Auto intent re-estimates a partial prior result', () async {
      final engine = _LargeMemoryEstimateEngine();
      final customProvider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(
          modelPath: 'large-model.gguf',
          preferredBackend: GpuBackend.auto,
          gpuLayers: 66,
          contextSize: 4096,
          modelBytesHint: 20 * 1024 * 1024 * 1024,
          autoTuneModelParams: true,
          autoTuneRequestedContextSize: 16384,
        ),
      );

      await customProvider.loadModel();

      expect(customProvider.settings.gpuLayers, ModelParams.maxGpuLayers);
      expect(customProvider.settings.contextSize, 16384);
      expect(customProvider.settings.autoTuneModelParams, isTrue);
    }, testOn: 'vm');

    test('Android Auto probes Vulkan before estimating GPU offload', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final engine = _AndroidVulkanProbeEstimateEngine();
      final customProvider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: mockSettingsService,
        initialSettings: const ChatSettings(
          modelPath: 'gemma-4-E2B-it-Q4_K_S.gguf',
          preferredBackend: GpuBackend.auto,
          gpuLayers: 99,
          autoTuneModelParams: true,
          contextSize: 8192,
          modelBytesHint: 4029586368,
        ),
      );

      await customProvider.loadModel();

      expect(engine.probeBackends, const [GpuBackend.vulkan]);
      expect(customProvider.settings.gpuLayers, greaterThan(0));
      expect(
        customProvider.availableDevices.any(
          (device) => device.toUpperCase().contains('VULKAN'),
        ),
        isTrue,
      );
    }, testOn: 'vm');

    test('applyModelPreset disables tools when unsupported', () {
      const model = DownloadableModel(
        name: 'No tools model',
        description: 'No tools preset model',
        url: 'https://example.com/no-tools.gguf',
        filename: 'no-tools.gguf',
        sizeBytes: 1,
        supportsToolCalling: false,
      );

      provider.updateToolsEnabled(true);
      provider.applyModelPreset(model);

      expect(provider.settings.toolsEnabled, isFalse);
    });

    test(
      'auto backend keeps preference while runtime backend is detected',
      () async {
        final engine = _MacFallbackEstimateEngine();
        final customProvider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(
            modelPath: 'test_model.gguf',
            gpuLayers: 32,
            preferredBackend: GpuBackend.auto,
          ),
        );

        await customProvider.loadModel();

        expect(customProvider.settings.gpuLayers, 32);
        expect(customProvider.settings.preferredBackend, GpuBackend.auto);
        expect(customProvider.activeBackend, 'METAL');
      },
      testOn: 'vm',
    );

    test(
      'reload keeps gpu layers when backend is explicitly selected',
      () async {
        final customProvider = ChatProvider(
          chatService: mockChatService,
          settingsService: mockSettingsService,
          initialSettings: const ChatSettings(
            modelPath: 'test_model.gguf',
            gpuLayers: 32,
            preferredBackend: GpuBackend.metal,
          ),
        );

        await customProvider.loadModel();
        expect(customProvider.settings.gpuLayers, 32);

        await customProvider.unloadModel();
        await customProvider.loadModel();
        expect(customProvider.settings.gpuLayers, 32);
        expect(customProvider.settings.preferredBackend, GpuBackend.metal);
      },
    );

    test(
      'applyModelPreset preserves manual tool preference when supported',
      () {
        const model = DownloadableModel(
          name: 'Forced tool model',
          description: 'Force tool test model',
          url: 'https://example.com/forced-tools.gguf',
          filename: 'forced-tools.gguf',
          sizeBytes: 1,
          supportsToolCalling: true,
        );

        provider.updateToolsEnabled(true);
        provider.applyModelPreset(model);

        expect(provider.settings.toolsEnabled, isTrue);
      },
    );

    test('built-in catalog is focused and Unsloth-first', () {
      expect(
        DownloadableModel.defaultModels.map((model) => model.name),
        orderedEquals(const [
          'FunctionGemma 270M',
          'Qwen3.5 0.8B Instruct',
          'Qwen3-ASR 0.6B',
          'Qwen3-TTS 1.7B Base',
          'Gemma 4 E2B it',
          'Gemma 4 E2B LiteRT-LM',
          'Gemma 4 E4B it',
          'Gemma 4 12B it',
          'Gemma 4 26B A4B it',
          'Gemma 4 31B it',
          'Qwen3.6 35B A3B',
        ]),
      );

      final ggufModels = DownloadableModel.defaultModels.where(
        (model) => model.filename.endsWith('.gguf'),
      );
      for (final model in ggufModels) {
        if (model.supportsSpeechToText || model.supportsTextToSpeech) {
          expect(model.distribution, 'ggml-org');
          expect(model.url, contains('huggingface.co/ggml-org/'));
        } else {
          expect(model.distribution, 'Unsloth');
          expect(model.url, contains('huggingface.co/unsloth/'));
        }
      }
    });

    test('Qwen3-ASR catalog entry pins its complete verified bundle', () {
      final model = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Qwen3-ASR 0.6B',
      );
      final modelSource = model.modelSource as RemoteModelAssetSource;
      final projectorSource =
          model.multimodalProjectorSource as RemoteModelAssetSource;
      final webModelSource = model.webModelSource as RemoteModelAssetSource;
      final webProjectorSource =
          model.webMultimodalProjectorSource as RemoteModelAssetSource;

      expect(model.supportsAudio, isTrue);
      expect(model.supportsSpeechToTextFor(web: false), isTrue);
      expect(model.supportsSpeechToTextFor(web: true), isTrue);
      expect(model.supportsAudioFor(web: true), isTrue);
      expect(model.isNativeOnly, isFalse);
      expect(model.isNativeDesktopOnly, isFalse);
      expect(model.isAvailableFor(web: false, mobile: true), isTrue);
      expect(model.isAvailableFor(web: false, mobile: false), isTrue);
      expect(model.isAvailableFor(web: true, mobile: false), isTrue);
      expect(model.sizeBytesFor(web: false), 1019141728);
      expect(model.sizeBytesFor(web: true), 1019141728);
      expect(model.preset.temperature, 0);
      expect(model.preset.topK, 1);
      expect(model.preset.topP, 1);
      expect(model.preset.penalty, 1);
      expect(model.preset.contextSize, 4096);
      expect(model.preset.maxTokens, 1024);
      expect(model.preset.thinkingEnabled, isFalse);
      expect(modelSource.sizeBytes, 804749248);
      expect(
        modelSource.sha256,
        'bca259818b50ca7c4c05e9bdb35a5dc04fa039653a6d6f3f0f331f96f6aa1971',
      );
      expect(projectorSource.sizeBytes, 214392480);
      expect(
        projectorSource.sha256,
        '41a342b5e4c514e968cb756de6cd1b7be39eff43c44c57a2ef5fc6522e36603d',
      );
      expect(
        modelSource.url,
        contains('928ab958557df9aa2ef1c93e0e83c7ad0933fae2'),
      );
      expect(
        projectorSource.url,
        contains('928ab958557df9aa2ef1c93e0e83c7ad0933fae2'),
      );
      expect(
        webModelSource.url,
        contains('928ab958557df9aa2ef1c93e0e83c7ad0933fae2'),
      );
      expect(webModelSource.filename, modelSource.filename);
      expect(webModelSource.sizeBytes, modelSource.sizeBytes);
      expect(webModelSource.sha256, modelSource.sha256);
      expect(
        webProjectorSource.url,
        contains('928ab958557df9aa2ef1c93e0e83c7ad0933fae2'),
      );
      expect(webProjectorSource.filename, projectorSource.filename);
      expect(webProjectorSource.sizeBytes, projectorSource.sizeBytes);
      expect(webProjectorSource.sha256, projectorSource.sha256);
    });

    test('Qwen3-TTS catalog entry pins its complete verified bundle', () {
      final model = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Qwen3-TTS 1.7B Base',
      );
      final modelSource = model.modelSource as RemoteModelAssetSource;
      final projectorSource =
          model.multimodalProjectorSource as RemoteModelAssetSource;
      final webModelSource = model.webModelSource as RemoteModelAssetSource;
      final webProjectorSource =
          model.webMultimodalProjectorSource as RemoteModelAssetSource;

      expect(model.supportsTextToSpeechFor(web: false), isTrue);
      expect(model.supportsTextToSpeechFor(web: true), isTrue);
      expect(model.supportsAudio, isFalse);
      expect(model.supportsSpeechToText, isFalse);
      expect(model.availability, ModelAvailability.all);
      expect(model.sizeBytesFor(web: false), 1482388192);
      expect(model.sizeBytesFor(web: true), 1482388192);
      expect(model.preset.temperature, 0.8);
      expect(model.preset.topK, 40);
      expect(model.preset.topP, 0.95);
      expect(model.preset.maxTokens, 512);
      expect(modelSource.sizeBytes, 1035965280);
      expect(
        modelSource.sha256,
        '8d18c94acb2addd042f97da63c98be144eafa76d0d9495177eab65130cf85129',
      );
      expect(projectorSource.sizeBytes, 446422912);
      expect(
        projectorSource.sha256,
        '6fd65188839bcd6ecc91b277ad471e22a0edfada4699a0fe82f1165c18cfcce2',
      );
      expect(
        modelSource.url,
        contains('ca27d74bc954b73dadab5b71ca265d87fc861a7c'),
      );
      expect(
        projectorSource.url,
        contains('ca27d74bc954b73dadab5b71ca265d87fc861a7c'),
      );
      expect(webModelSource.url, isNot(contains('?download=true')));
      expect(webModelSource.filename, modelSource.filename);
      expect(webModelSource.sizeBytes, modelSource.sizeBytes);
      expect(webModelSource.sha256, modelSource.sha256);
      expect(webProjectorSource.url, isNot(contains('?download=true')));
      expect(webProjectorSource.filename, projectorSource.filename);
      expect(webProjectorSource.sizeBytes, projectorSource.sizeBytes);
      expect(webProjectorSource.sha256, projectorSource.sha256);

      provider.applyModelPreset(model);
      expect(provider.settings.modelSupportsTextToSpeech, isTrue);
      expect(provider.settings.modelSupportsSpeechToText, isFalse);
      expect(provider.settings.modelSupportsAudio, isFalse);
    });

    test('Qwen3.5 0.8B uses Unsloth Q4_K_M non-thinking defaults', () {
      final qwenModels = DownloadableModel.defaultModels
          .where((model) => model.name.startsWith('Qwen3.5 '))
          .toList(growable: false);

      expect(qwenModels, hasLength(1));

      for (final model in qwenModels) {
        expect(model.url, contains('huggingface.co/unsloth/Qwen3.5-'));
        expect(model.url, contains('Q4_K_M.gguf'));
        expect(model.supportsThinking, isTrue);
        expect(model.preset.thinkingEnabled, isFalse);
        expect(model.preset.temperature, 0.7);
        expect(model.preset.topK, 20);
        expect(model.preset.topP, 0.8);
        expect(model.preset.penalty, 1.0);
      }

      final small = qwenModels.singleWhere(
        (model) => model.name == 'Qwen3.5 0.8B Instruct',
      );
      expect(small.preset.contextSize, 4096);
    });

    test('Gemma 4 presets use the recommended sampling configuration', () {
      final gemmaModels = DownloadableModel.defaultModels
          .where((model) => model.name.startsWith('Gemma 4 '))
          .toList(growable: false);

      expect(gemmaModels, isNotEmpty);
      for (final model in gemmaModels) {
        expect(model.preset.temperature, 1.0, reason: model.name);
        expect(model.preset.topK, 64, reason: model.name);
        expect(model.preset.topP, 0.95, reason: model.name);
        expect(model.preset.minP, 0.0, reason: model.name);
        expect(model.preset.penalty, 1.0, reason: model.name);
        expect(model.preset.thinkingEnabled, isFalse, reason: model.name);
      }
    });

    test(
      'large models remain desktop-only while speech models are universal',
      () {
        final desktopModels = DownloadableModel.defaultModels
            .where((model) => model.isNativeDesktopOnly)
            .toList(growable: false);

        expect(
          desktopModels.map((model) => model.name),
          orderedEquals(const [
            'Gemma 4 12B it',
            'Gemma 4 26B A4B it',
            'Gemma 4 31B it',
            'Qwen3.6 35B A3B',
          ]),
        );
        for (final model in desktopModels) {
          expect(model.isAvailableFor(web: false, mobile: false), isTrue);
          expect(model.isAvailableFor(web: false, mobile: true), isFalse);
          expect(model.isAvailableFor(web: true, mobile: false), isFalse);
        }

        final qwenAsr = DownloadableModel.defaultModels.singleWhere(
          (model) => model.name == 'Qwen3-ASR 0.6B',
        );
        expect(qwenAsr.isNativeOnly, isFalse);
        expect(qwenAsr.isAvailableFor(web: false, mobile: true), isTrue);
        expect(qwenAsr.isAvailableFor(web: false, mobile: false), isTrue);
        expect(qwenAsr.isAvailableFor(web: true, mobile: false), isTrue);

        final qwenTts = DownloadableModel.defaultModels.singleWhere(
          (model) => model.name == 'Qwen3-TTS 1.7B Base',
        );
        expect(qwenTts.isNativeDesktopOnly, isFalse);
        expect(qwenTts.isAvailableFor(web: false, mobile: true), isTrue);
        expect(qwenTts.isAvailableFor(web: false, mobile: false), isTrue);
        expect(qwenTts.isAvailableFor(web: true, mobile: false), isTrue);

        final gemmaE4b = DownloadableModel.defaultModels.singleWhere(
          (model) => model.name == 'Gemma 4 E4B it',
        );
        expect(gemmaE4b.isNativeDesktopOnly, isFalse);
        expect(gemmaE4b.isAvailableFor(web: false, mobile: true), isTrue);
        expect(gemmaE4b.supportsAudioFor(web: false), isTrue);
      },
    );

    test('Qwen3-ASR preset persists the dedicated STT declaration', () {
      final model = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Qwen3-ASR 0.6B',
      );

      provider.applyModelPreset(model);

      expect(provider.settings.modelSupportsAudio, isTrue);
      expect(provider.settings.modelSupportsSpeechToText, isTrue);
    });

    test('Gemma 4 presets expose platform-specific audio capabilities', () {
      final ggufModel = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Gemma 4 E2B it',
      );
      final liteRtModel = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Gemma 4 E2B LiteRT-LM',
      );

      expect(ggufModel.supportsAudioFor(web: false), isTrue);
      expect(ggufModel.supportsAudioFor(web: true), isFalse);
      expect(
        ggufModel.mediaInputModeFor(web: false),
        ModelMediaInputMode.externalProjector,
      );
      expect(liteRtModel.supportsAudioFor(web: false), isTrue);
      expect(liteRtModel.supportsAudioFor(web: true), isFalse);
      expect(
        liteRtModel.mediaInputModeFor(web: false),
        ModelMediaInputMode.direct,
      );
      expect(
        liteRtModel.mediaInputModeFor(web: true),
        ModelMediaInputMode.none,
      );
    });

    test('Gemma 4 E2B GGUF pins its verified native bundle', () {
      final model = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Gemma 4 E2B it',
      );
      final nativeModelSource = model.modelSource as RemoteModelAssetSource;
      final nativeProjectorSource =
          model.multimodalProjectorSource as RemoteModelAssetSource;
      final webModelSource = model.webModelSource as RemoteModelAssetSource;
      final webProjectorSource =
          model.webMultimodalProjectorSource as RemoteModelAssetSource;

      expect(
        nativeModelSource.url,
        'https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/90f9618340396838ee7ff5b0ba2da27da62953d3/gemma-4-E2B-it-Q4_K_S.gguf?download=true',
      );
      expect(nativeModelSource.filename, 'gemma-4-E2B-it-Q4_K_S.gguf');
      expect(nativeModelSource.sizeBytes, 3043932288);
      expect(
        nativeModelSource.sha256,
        '0a2fac16f388b4839f075dedb681357aec3e73a96bd66b413e462b6853550c99',
      );
      expect(
        nativeProjectorSource.url,
        'https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/90f9618340396838ee7ff5b0ba2da27da62953d3/mmproj-F16.gguf?download=true',
      );
      expect(nativeProjectorSource.filename, 'gemma-4-E2B-it-mmproj-F16.gguf');
      expect(nativeProjectorSource.sizeBytes, 985654080);
      expect(
        nativeProjectorSource.sha256,
        '140be8d7849741f88c50757d529b84373ee8e27052cc2236855b537f4a8215fa',
      );
      expect(
        model.sizeBytesFor(web: false),
        nativeModelSource.sizeBytes! + nativeProjectorSource.sizeBytes!,
      );

      expect(
        webModelSource.url,
        'https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/main/gemma-4-E2B-it-Q4_K_S.gguf?download=true',
      );
      expect(webModelSource.filename, nativeModelSource.filename);
      expect(webModelSource.sizeBytes, 3043934304);
      expect(webModelSource.sha256, isNull);
      expect(
        webModelSource.cacheKey,
        // Asset identity deliberately excludes size metadata, so existing
        // browser cache entries keep the same key after the corrected size.
        const RemoteModelAssetSource(
          url:
              'https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/main/gemma-4-E2B-it-Q4_K_S.gguf?download=true',
          filename: 'gemma-4-E2B-it-Q4_K_S.gguf',
          sizeBytes: 3043927168,
        ).cacheKey,
      );
      expect(
        webProjectorSource.url,
        'https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/main/mmproj-F16.gguf?download=true',
      );
      expect(webProjectorSource.filename, nativeProjectorSource.filename);
      expect(webProjectorSource.sizeBytes, 985654080);
      expect(webProjectorSource.sha256, isNull);
      expect(
        webProjectorSource.cacheKey,
        const RemoteModelAssetSource(
          url:
              'https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/main/mmproj-F16.gguf?download=true',
          filename: 'gemma-4-E2B-it-mmproj-F16.gguf',
        ).cacheKey,
      );
      expect(model.sizeBytesFor(web: true), 4029588384);
    });

    test('Gemma 4 E2B LiteRT-LM pins its verified native bundle', () {
      final model = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Gemma 4 E2B LiteRT-LM',
      );
      final nativeSource = model.modelSource as RemoteModelAssetSource;
      final webSource = model.webModelSource as RemoteModelAssetSource;

      expect(
        nativeSource.url,
        'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/6b78abd019e61a1ca4cbe3b212d2c9ce8ff38a94/gemma-4-E2B-it.litertlm?download=true',
      );
      expect(nativeSource.filename, 'gemma-4-E2B-it.litertlm');
      expect(nativeSource.sizeBytes, 2588147712);
      expect(
        nativeSource.sha256,
        '181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c',
      );
      expect(model.sizeBytesFor(web: false), 2588147712);
      expect(model.supportsAudioFor(web: false), isTrue);
      expect(model.supportsSpeechToTextFor(web: false), isFalse);
      expect(model.mediaInputModeFor(web: false), ModelMediaInputMode.direct);

      expect(
        webSource.url,
        'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it-web.litertlm?download=true',
      );
      expect(webSource.filename, 'gemma-4-E2B-it-web.litertlm');
      expect(webSource.sizeBytes, 2008432640);
      expect(webSource.sha256, isNull);
      expect(model.sizeBytesFor(web: true), 2008432640);
      expect(model.supportsAudioFor(web: true), isFalse);
      expect(model.supportsSpeechToTextFor(web: true), isFalse);
      expect(model.mediaInputModeFor(web: true), ModelMediaInputMode.none);
    });

    test(
      'native LiteRT-LM preset enables direct audio after model load',
      () async {
        final liteRtModel = DownloadableModel.defaultModels.singleWhere(
          (model) => model.name == 'Gemma 4 E2B LiteRT-LM',
        );

        provider.updateModelPath('gemma-4-E2B-it.litertlm');
        provider.applyModelPreset(liteRtModel);
        await provider.loadModel();

        expect(provider.settings.modelSupportsAudio, isTrue);
        expect(provider.settings.directMediaInput, isTrue);
        expect(provider.supportsAudio, isTrue);
        expect(provider.canAttachMedia, isTrue);
        expect(provider.hasConfiguredMmproj, isFalse);
      },
      testOn: 'vm',
    );

    test('applyModelPreset prefers CPU for Qwen3.5 0.8B on Android', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final qwenModel = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Qwen3.5 0.8B Instruct',
      );

      provider.applyModelPreset(qwenModel);

      expect(provider.settings.preferredBackend, GpuBackend.cpu);
      expect(provider.settings.gpuLayers, 0);
    }, testOn: 'vm');

    test('applyModelPreset reduces Android context for Qwen3.5 0.8B', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final qwenModel = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Qwen3.5 0.8B Instruct',
      );

      provider.applyModelPreset(qwenModel);

      expect(provider.settings.contextSize, 2048);
    }, testOn: 'vm');

    test('applyModelPreset keeps web defaults for Qwen3.5 0.8B', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final qwenModel = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Qwen3.5 0.8B Instruct',
      );

      provider.applyModelPreset(qwenModel);

      expect(provider.settings.preferredBackend, isNot(GpuBackend.cpu));
      expect(provider.settings.contextSize, isNot(2048));
    }, testOn: 'browser');

    test('applyModelPreset uses LiteRT-LM preset values on Android', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final liteRtModel = DownloadableModel.defaultModels.singleWhere(
        (model) => model.name == 'Gemma 4 E2B LiteRT-LM',
      );

      provider.applyModelPreset(liteRtModel);

      expect(provider.settings.preferredBackend, GpuBackend.auto);
      expect(provider.settings.gpuLayers, liteRtModel.preset.gpuLayers);
      expect(provider.settings.contextSize, liteRtModel.preset.contextSize);
      expect(provider.settings.maxTokens, liteRtModel.preset.maxTokens);
    });
  });

  group('MockChatService Tests', () {
    test('cleanResponse trims whitespace', () {
      final result = mockChatService.cleanResponse('  hello world  ');
      expect(result, '  hello world  '); // MockChatService doesn't trim
    });
  });
}

class _MetadataEngine extends MockLlamaEngine {
  final Map<String, String> metadata;

  _MetadataEngine(this.metadata, {super.backend});

  @override
  Future<Map<String, String>> getMetadata() async => metadata;
}

class _JsonResponseEngine extends MockLlamaEngine {
  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    yield LlamaCompletionChunk(
      id: 'json-id',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'mock-model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(
            content: '{"response":"Hello from JSON envelope."}',
          ),
        ),
      ],
    );
  }
}

class _ThinkTaggedResponseEngine extends MockLlamaEngine {
  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    yield LlamaCompletionChunk(
      id: 'think-id',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'mock-model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(
            content: '<think>plan first</think>Final answer.',
          ),
        ),
      ],
    );
  }
}

class _MinistralPlainReasoningEngine extends MockLlamaEngine {
  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    yield LlamaCompletionChunk(
      id: 'ministral-plain-id',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'mock-model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(
            content:
                'Alright, the user has greeted me. I should respond politely.\n\nResponse:\n"Hello! How can I help you today?"Hello! How can I help you today?',
          ),
        ),
      ],
    );
  }
}

class _ToolCaptureEngine extends MockLlamaEngine {
  int createCallCount = 0;
  List<ToolDefinition>? lastTools;
  ToolChoice? lastToolChoice;

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    createCallCount++;
    lastTools = tools;
    lastToolChoice = toolChoice;

    yield LlamaCompletionChunk(
      id: 'capture-id',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'mock-model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(content: 'ok'),
        ),
      ],
    );
  }
}

class _SinglePassToolCallEngine extends MockLlamaEngine {
  _SinglePassToolCallEngine({this.callFinishReason});

  /// The finish reason of the reply that carries the call.
  final String? callFinishReason;
  int createCallCount = 0;

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    createCallCount++;
    if (createCallCount > 1) {
      yield LlamaCompletionChunk(
        id: 'single-pass-tool-continuation',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'mock-model',
        choices: [
          LlamaCompletionChunkChoice(
            index: 0,
            delta: LlamaCompletionChunkDelta(content: 'It is sunny in Seoul.'),
          ),
        ],
      );
      return;
    }

    yield LlamaCompletionChunk(
      id: 'single-pass-tool-call',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'mock-model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(
            toolCalls: [
              LlamaCompletionChunkToolCall(
                index: 0,
                id: 'call_1',
                type: 'function',
                function: LlamaCompletionChunkFunction(
                  name: 'getWeather',
                  arguments: '{"city":"Seoul"}',
                ),
              ),
            ],
          ),
          finishReason: callFinishReason,
        ),
      ],
    );
  }
}

/// A backend whose runtime reports, or cannot report, token-limit truncation.
class _LimitReportingBackend extends MockLlamaBackend
    implements BackendGenerationLimitSupport {
  _LimitReportingBackend(this.generationLimitUnsupportedReason);

  @override
  final String? generationLimitUnsupportedReason;
}

class _ThinkingControlCaptureEngine extends MockLlamaEngine {
  GenerationParams? lastParams;
  bool? lastEnableThinking;
  Map<String, dynamic>? lastTemplateKwargs;

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    lastParams = params;
    lastEnableThinking = enableThinking;
    lastTemplateKwargs = chatTemplateKwargs;

    yield LlamaCompletionChunk(
      id: 'thinking-control',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'mock-model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(content: 'ok'),
        ),
      ],
    );
  }
}

class _MacFallbackEstimateEngine extends MockLlamaEngine {
  @override
  Future<({int total, int free})> getVramInfo() async => (total: 0, free: 0);

  @override
  Future<String> getBackendName() async => 'CPU, METAL';

  @override
  Future<String> getAvailableBackends() async => 'CPU, METAL';
}

class _LargeMemoryEstimateEngine extends MockLlamaEngine {
  @override
  Future<({int total, int free})> getVramInfo() async =>
      (total: 64 * 1024 * 1024 * 1024, free: 56 * 1024 * 1024 * 1024);

  @override
  Future<String> getBackendName() async => 'METAL';

  @override
  Future<String> getAvailableBackends() async => 'CPU, METAL';
}

class _AndroidVulkanProbeEstimateEngine extends MockLlamaEngine {
  List<GpuBackend> probeBackends = const [];
  bool _probed = false;

  @override
  Future<List<GpuDeviceInfo>> listGpuDevices({
    List<GpuBackend> probeBackends = const [],
  }) async {
    this.probeBackends = List<GpuBackend>.from(probeBackends);
    _probed = true;
    return const [
      GpuDeviceInfo(
        backend: GpuBackend.vulkan,
        mainGpu: 0,
        name: 'Vulkan0',
        description: 'Pixel GPU',
        deviceId: 'pixel-gpu',
        type: GpuDeviceType.integratedGpu,
        memoryFreeBytes: 6 * 1024 * 1024 * 1024,
        memoryTotalBytes: 8 * 1024 * 1024 * 1024,
      ),
    ];
  }

  @override
  Future<({int total, int free})> getVramInfo() async => _probed
      ? (total: 8 * 1024 * 1024 * 1024, free: 6 * 1024 * 1024 * 1024)
      : (total: 0, free: 0);

  @override
  Future<String> getAvailableBackends() async =>
      _probed ? 'CPU, VULKAN' : 'llama.cpp, LiteRT-LM';
}

class _UnloadRecordingEngine extends MockLlamaEngine {
  int unloadModelCalls = 0;

  @override
  Future<void> unloadModel() async {
    unloadModelCalls += 1;
    initialized = false;
  }
}

class _GatedCreateEngine extends MockLlamaEngine {
  final Completer<void> firstChunkSent = Completer<void>();
  Completer<void>? release;

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    final gate = release;
    if (gate == null) {
      yield* super.create(messages, params: params);
      return;
    }
    release = null;
    lastCreateMessages = List<LlamaChatMessage>.from(messages);
    yield _chunk('Partial');
    firstChunkSent.complete();
    await gate.future;
    yield _chunk(' complete answer');
  }

  LlamaCompletionChunk _chunk(String content) => LlamaCompletionChunk(
    id: 'gated-id',
    object: 'chat.completion.chunk',
    created: 1234567890,
    model: 'mock-model',
    choices: [
      LlamaCompletionChunkChoice(
        index: 0,
        delta: LlamaCompletionChunkDelta(content: content),
      ),
    ],
  );
}

class _TokenizerlessEngine extends MockLlamaEngine {
  _TokenizerlessEngine(this.tokenCountError);

  final Object tokenCountError;

  @override
  Future<int> getTokenCount(String text) async => throw tokenCountError;
}

class _FailingCreateEngine extends MockLlamaEngine {
  _FailingCreateEngine(this.error);

  final Object error;

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    throw error;
  }
}

class _RecordingModelService
    implements
        app_model_service.ModelService,
        app_model_service.WebCachePrefetchModelService {
  _RecordingModelService({
    this.supportsPrefetch = true,
    this.downloadError,
    this.modelsDir = 'browser-cache',
    this.cacheState,
    this.holdDownload,
  });

  final bool supportsPrefetch;
  final Object? downloadError;
  final String modelsDir;
  final app_model_service.ModelProfileCacheState? cacheState;
  final Future<void> Function()? holdDownload;
  int downloadCalls = 0;
  int cacheStateCalls = 0;
  DownloadableModel? lastModel;

  @override
  Future<bool> supportsWebCachePrefetch() async => supportsPrefetch;

  @override
  Future<String> getModelsDirectory() async => modelsDir;

  @override
  Future<Set<String>> getDownloadedModels(
    List<DownloadableModel> models,
  ) async {
    return <String>{};
  }

  @override
  Future<app_model_service.ModelProfileCacheState> getModelCacheState(
    DownloadableModel model,
  ) async {
    cacheStateCalls += 1;
    final configured = cacheState;
    if (configured != null) {
      return configured;
    }
    final mmprojSource = model.multimodalProjectorSource;
    return app_model_service.ModelProfileCacheState(
      model: app_model_service.ModelAssetCacheState(
        role: ModelAssetRole.model,
        label: model.modelSource.displayName,
        isAvailable: false,
      ),
      multimodalProjector: mmprojSource == null
          ? null
          : app_model_service.ModelAssetCacheState(
              role: ModelAssetRole.multimodalProjector,
              label: mmprojSource.displayName,
              isAvailable: false,
            ),
    );
  }

  @override
  Future<void> downloadModel({
    required DownloadableModel model,
    required String modelsDir,
    required CancelToken cancelToken,
    required void Function(double progress) onProgress,
    Function(app_model_service.ModelDownloadProgress progress)?
    onProgressDetail,
    required Function(String filename) onSuccess,
    required Function(dynamic error) onError,
  }) async {
    downloadCalls += 1;
    lastModel = model;
    await holdDownload?.call();
    if (downloadError != null) {
      onError(downloadError);
      return;
    }
    onProgress(0.0);
    onProgress(0.5);
    onProgress(1.0);
    onSuccess(model.filename);
  }

  @override
  Future<void> deleteModel(
    String modelsDir,
    DownloadableModel model, {
    bool removeAllCopies = false,
  }) async {}
}

mixin _RendersChatTemplate on MockLlamaEngine {
  String get chatTemplateSource;

  @override
  Future<LlamaChatTemplateResult> chatTemplate(
    List<LlamaChatMessage> messages, {
    bool addAssistant = true,
    Map<String, dynamic>? jsonSchema,
    List<ToolDefinition>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? customTemplate,
    String? sourceLangCode,
    String? targetLangCode,
    bool includeTokenCount = true,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async => ChatTemplateEngine.render(
    templateSource: chatTemplateSource,
    messages: messages,
    metadata: const {},
    addAssistant: addAssistant,
    tools: tools,
    toolChoice: toolChoice,
    parallelToolCalls: parallelToolCalls,
    enableThinking: enableThinking,
  );
}

class _TwoCallTextEngine extends MockLlamaEngine with _RendersChatTemplate {
  @override
  final String chatTemplateSource;
  final String Function(String city) callText;
  int createCallCount = 0;

  _TwoCallTextEngine({
    required this.chatTemplateSource,
    required this.callText,
  });

  @override
  Future<Map<String, String>> getMetadata() async => {
    'tokenizer.chat_template': chatTemplateSource,
  };

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    createCallCount++;
    yield LlamaCompletionChunk(
      id: 'two-call-$createCallCount',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'mock-model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(
            content: createCallCount > 1
                ? 'London is showing the simulated forecast.'
                : callText('London') + callText('Paris'),
          ),
        ),
      ],
    );
  }
}

class _FunctionGemmaRawCallTextEngine extends MockLlamaEngine
    with _RendersChatTemplate {
  int createCallCount = 0;

  @override
  String get chatTemplateSource => '<start_function_declaration>';

  @override
  Future<Map<String, String>> getMetadata() async => {
    'tokenizer.chat_template': chatTemplateSource,
  };

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    createCallCount++;
    if (createCallCount > 1) {
      yield LlamaCompletionChunk(
        id: 'function-gemma-continuation',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'mock-model',
        choices: [
          LlamaCompletionChunkChoice(
            index: 0,
            delta: LlamaCompletionChunkDelta(
              content: 'London is showing the simulated forecast.',
            ),
          ),
        ],
      );
      return;
    }

    yield LlamaCompletionChunk(
      id: 'function-gemma-tool',
      object: 'chat.completion.chunk',
      created: 1,
      model: 'mock-model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: LlamaCompletionChunkDelta(
            content:
                '<start_function_call>call getWeather{city:<escape>London<escape>}<end_function_call>',
          ),
        ),
      ],
    );
  }
}
