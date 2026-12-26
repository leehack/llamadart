@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart_chat_example/models/chat_settings.dart';
import 'package:llamadart_chat_example/models/downloadable_model.dart';
import 'package:llamadart_chat_example/providers/chat_provider.dart';
import 'package:llamadart_chat_example/services/model_service_base.dart';
import 'package:llamadart_chat_example/services/model_service_io.dart';
import 'package:path/path.dart' as p;

import 'mocks.dart';

enum _Phase { verification, initialization, projector }

enum _Action { release, selectB, reselectA, switchToB, unloadFails, dispose }

void main() {
  for (final phase in _Phase.values) {
    for (final action in _Action.values) {
      test('${phase.name} then ${action.name}', () async {
        final directory = await Directory.systemTemp.createTemp();
        addTearDown(() => directory.delete(recursive: true));
        final modelA = await File(p.join(directory.path, 'a.gguf')).create();
        final modelB = await File(p.join(directory.path, 'b.gguf')).create();
        final projector = await File(
          p.join(directory.path, 'projector.gguf'),
        ).create();
        final gate = _Gate();
        final service = _LifecycleChatService(
          blockedInitialization: phase == _Phase.initialization ? gate : null,
          blockedProjector: phase == _Phase.projector ? gate : null,
        );
        final modelService = _LifecycleModelService(
          phase == _Phase.verification ? gate : null,
        );
        final provider = ChatProvider(
          chatService: service,
          settingsService: MockSettingsService(),
          modelService: modelService,
          initialSettings: ChatSettings(modelPath: modelB.path),
        );
        var disposed = false;
        void dispose() {
          if (!disposed) {
            disposed = true;
            provider.dispose();
          }
        }

        addTearDown(() async {
          dispose();
          await service.disposed.future;
        });

        final conversationB = provider.activeConversationId;
        provider.createConversation();
        provider.updateModelPath(modelA.path);
        Future<bool>? attaching;
        Future<void>? loading;
        if (phase == _Phase.projector) {
          await provider.loadModel();
          provider.updateMmprojPath(projector.path);
          attaching = provider.loadConfiguredMmproj();
        } else {
          loading = provider.loadModel();
        }

        Future<void>? decision;
        Object? unloadFailure;
        try {
          await gate.entered.future.timeout(const Duration(seconds: 5));
          switch (action) {
            case _Action.release:
              decision = () async {
                await provider.unloadModel();
                provider.updateModelPath('');
                await modelA.delete();
              }();
            case _Action.selectB:
              provider.updateModelPath(modelB.path);
              provider.updateMmprojPath('');
              decision = provider.loadModel();
            case _Action.reselectA:
              decision = provider.loadModel();
            case _Action.switchToB:
              decision = provider.switchConversation(conversationB);
            case _Action.unloadFails:
              service.nextUnloadFails = true;
              decision = () async {
                try {
                  await provider.unloadModel();
                } catch (error) {
                  unloadFailure = error;
                }
              }();
            case _Action.dispose:
              dispose();
              decision = service.disposed.future;
          }
          if (phase == _Phase.verification &&
              (action == _Action.selectB || action == _Action.switchToB)) {
            await decision.timeout(const Duration(seconds: 2));
            expect(service.activeModel, modelB.path);
          } else {
            await Future.any<void>([
              decision,
              Future<void>.delayed(const Duration(milliseconds: 20)),
            ]);
          }
        } finally {
          gate.finish.complete();
          await loading;
          await attaching;
          await decision;
        }

        expect(provider.isInitializing, isFalse);
        expect(provider.error, isNull);
        expect(provider.sharedModelIntegrityError, isNull);
        expect(service.overlapped, isFalse);
        expect(await modelA.exists(), action != _Action.release);
        expect(await modelB.exists(), isTrue);
        expect(await projector.exists(), isTrue);
        if (action == _Action.dispose) {
          expect(service.activeModel, isNull);
          expect(provider.isLoaded, isFalse);
          return;
        }

        final expectedModel = switch (action) {
          _Action.release => null,
          _Action.unloadFails when phase == _Phase.verification => null,
          _Action.selectB ||
          _Action.switchToB when phase != _Phase.initialization => modelB.path,
          _ => modelA.path,
        };
        expect(service.activeModel, expectedModel);
        expect(provider.isLoaded, expectedModel != null);
        expect(provider.isMmprojLoaded, service.mockEngine.mmprojLoaded);
        if (action == _Action.unloadFails) {
          expect(unloadFailure, isA<StateError>());
        }
        if (phase == _Phase.verification && action == _Action.reselectA) {
          expect(modelService.verificationCalls, 1);
          expect(service.initializations, [modelA.path]);
        }
        if (attaching != null && action != _Action.dispose) {
          expect(await attaching, isFalse);
        }
      });
    }
  }

  test(
    'release during initialization leaves a waiting replacement loaded',
    () async {
      final gate = _Gate();
      final service = _LifecycleChatService(blockedInitialization: gate);
      final provider = ChatProvider(
        chatService: service,
        settingsService: MockSettingsService(),
        modelService: _LifecycleModelService(null),
        initialSettings: const ChatSettings(modelPath: 'a.gguf'),
      );
      addTearDown(() async {
        provider.dispose();
        await service.disposed.future;
      });

      final original = provider.loadModel();
      Future<void>? release;
      Future<ModelLoadResult>? replacement;
      try {
        await gate.entered.future.timeout(const Duration(seconds: 5));
        release = provider.unloadModel();
        provider.updateModelPath('b.gguf');
        replacement = provider.loadModel();
      } finally {
        gate.finish.complete();
        await release;
        await replacement;
      }

      expect(await original, ModelLoadResult.skipped);
      expect(await replacement, ModelLoadResult.loaded);
      expect(service.initializations, ['a.gguf', 'b.gguf']);
      expect(service.activeModel, 'b.gguf');
      expect(service.overlapped, isFalse);
      expect(provider.isInitializing, isFalse);
      expect(provider.isLoaded, isTrue);
    },
  );
  test('an abandoned app-local check frees the previous engine', () async {
    final directory = await Directory.systemTemp.createTemp();
    addTearDown(() => directory.delete(recursive: true));
    final catalog = DownloadableModel.defaultModels.firstWhere(
      (model) => model.modelSource is RemoteModelAssetSource,
    );
    final gate = _Gate();
    final service = _LifecycleChatService();
    final provider = ChatProvider(
      chatService: service,
      settingsService: MockSettingsService(),
      modelService: _LifecycleModelService(
        null,
        modelsDirectory: directory.path,
        appLocalCheck: gate,
      ),
      initialSettings: const ChatSettings(modelPath: 'original.gguf'),
    );
    addTearDown(() async {
      provider.dispose();
      await service.disposed.future;
    });
    expect(await provider.loadModel(), ModelLoadResult.loaded);
    provider.updateModelPath(p.join(directory.path, catalog.filename));
    final checking = provider.loadModel();
    try {
      await gate.entered.future.timeout(const Duration(seconds: 5));
      provider.updateModelPath('unrequested.gguf');
    } finally {
      gate.finish.complete();
    }

    expect(await checking, ModelLoadResult.skipped);
    expect(provider.isInitializing, isFalse);
    expect(provider.isLoaded, isFalse);
    expect(service.activeModel, isNull);
  });
}

class _Gate {
  final entered = Completer<void>();
  final finish = Completer<void>();

  Future<void> holdOnce() async {
    if (entered.isCompleted) return;
    entered.complete();
    await finish.future;
  }
}

class _LifecycleModelService extends ModelServiceIO {
  _LifecycleModelService(this.gate, {this.modelsDirectory, this.appLocalCheck});

  final _Gate? gate;
  final String? modelsDirectory;
  final _Gate? appLocalCheck;
  int verificationCalls = 0;

  @override
  Future<String> getModelsDirectory() async =>
      modelsDirectory ?? await super.getModelsDirectory();

  @override
  Future<ModelProfileCacheState> getModelCacheState(
    DownloadableModel model,
  ) async {
    if (appLocalCheck case final check?) {
      await check.holdOnce();
      return ModelProfileCacheState(
        model: ModelAssetCacheState(
          role: ModelAssetRole.model,
          label: model.name,
          isAvailable: true,
        ),
      );
    }
    return super.getModelCacheState(model);
  }

  @override
  Future<String?> verifySharedPinnedAssets({
    String? modelPath,
    String? projectorPath,
    CancelToken? cancelToken,
  }) async {
    verificationCalls++;
    await gate?.holdOnce();
    return null;
  }
}

class _LifecycleChatService extends MockChatService {
  _LifecycleChatService({this.blockedInitialization, this.blockedProjector});

  final _Gate? blockedInitialization;
  final _Gate? blockedProjector;
  final disposed = Completer<void>();
  final initializations = <String>[];
  bool nextUnloadFails = false;
  bool overlapped = false;
  int _operations = 0;
  Future<void>? _activeOperation;

  String? get activeModel =>
      mockEngine.isReady ? mockEngine.lastLoadedModelPath : null;

  Future<void> _native(Future<void> Function() run) async {
    if (_operations++ != 0) overlapped = true;
    try {
      final active = _activeOperation = run();
      await active;
    } finally {
      _operations--;
      if (_operations == 0) _activeOperation = null;
    }
  }

  @override
  Future<void> init(
    ChatSettings settings, {
    void Function(double progress)? onProgress,
    String? liteRtLmCacheDir,
    bool eagerLoadMultimodalProjector = true,
    bool eagerWarmUpLiteRtLmRuntime = true,
  }) => _native(() async {
    initializations.add(settings.modelPath!);
    await blockedInitialization?.holdOnce();
    await super.init(
      settings,
      onProgress: onProgress,
      liteRtLmCacheDir: liteRtLmCacheDir,
      eagerLoadMultimodalProjector: eagerLoadMultimodalProjector,
      eagerWarmUpLiteRtLmRuntime: eagerWarmUpLiteRtLmRuntime,
    );
  });

  @override
  Future<void> loadMultimodalProjector(String mmprojPath) => _native(() async {
    await blockedProjector?.holdOnce();
    mockEngine.lastLoadedMmprojPath = mmprojPath;
    mockEngine.mmprojLoaded = true;
  });

  @override
  Future<void> unloadModel() async {
    if (nextUnloadFails) {
      nextUnloadFails = false;
      throw StateError('Unload failed');
    }
    if (!mockEngine.isReady) return;
    await _native(() async {
      mockEngine.initialized = false;
      mockEngine.mmprojLoaded = false;
    });
  }

  @override
  Future<void> unloadMultimodalProjector() async {
    await _native(() async => mockEngine.mmprojLoaded = false);
  }

  @override
  Future<void> dispose() async {
    await _activeOperation;
    mockEngine.initialized = false;
    mockEngine.mmprojLoaded = false;
    await super.dispose();
    disposed.complete();
  }
}
