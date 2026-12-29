import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/models/chat_settings.dart';
import 'package:llamadart_chat_example/providers/chat_provider.dart';
import 'package:llamadart_chat_example/services/chat_service.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_controller.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_platform.dart';

import 'mocks.dart';
import 'support/fake_cuda_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const cudaSettings = ChatSettings(
    modelPath: 'model.gguf',
    preferredBackend: GpuBackend.cuda,
    gpuLayers: 99,
  );

  test('the browser factory has no runtime controller', () {
    expect(createCudaRuntimeController(), isNull);
  }, skip: !kIsWeb);

  test('native factory admits only Windows x64', () {
    expect(
      createCudaRuntimeController(operatingSystem: 'windows', isX64: false),
      isNull,
    );
    expect(
      createCudaRuntimeController(operatingSystem: 'linux', isX64: true),
      isNull,
    );
    final supported = createCudaRuntimeController(
      operatingSystem: 'windows',
      isX64: true,
    );
    expect(supported, isNotNull);
    supported!.dispose();
  }, skip: kIsWeb);

  test('a host refusal leaves a cached installation removable', () async {
    final refusal = LlamaUnsupportedException('The NVIDIA driver is too old.');
    final runtime = FakeCudaRuntime()
      ..hostError = refusal
      ..stored = FakeCudaRuntime.installation;
    final controller = runtime.createController();
    addTearDown(controller.dispose);

    expect(controller.status, CudaRuntimeStatus.checking);
    await controller.ready;
    expect(controller.status, CudaRuntimeStatus.unavailable);
    expect(controller.error, same(refusal));
    expect(controller.usableDirectory, isNull);
    expect(controller.canRemove, isTrue);
    await controller.install();
    expect(runtime.installs, 0);

    expect(await controller.remove(), isTrue);
    expect(controller.status, CudaRuntimeStatus.unavailable);
    expect(controller.installation, isNull);
    runtime.hostError = null;
    await controller.refresh();
    expect(controller.status, CudaRuntimeStatus.available);
    expect(runtime.installs, 0);
  });

  test(
    'install reports both stages and waits for cooperative cancel',
    () async {
      final runtime = FakeCudaRuntime();
      final controller = runtime.createController();
      addTearDown(controller.dispose);
      await controller.ready;
      expect(controller.status, CudaRuntimeStatus.available);
      expect(runtime.installs, 0);

      final install = controller.install();
      expect(controller.status, CudaRuntimeStatus.installing);
      await controller.install();
      expect(runtime.installs, 1);
      runtime.report(LlamaCppCudaRuntimeStage.downloading, knownTotal: false);
      expect(controller.progress!.fraction, isNull);
      runtime.report(LlamaCppCudaRuntimeStage.extracting);
      expect(controller.progress!.stage, LlamaCppCudaRuntimeStage.extracting);
      expect(controller.progress!.fraction, 0.5);

      controller.cancelDownload();
      expect(runtime.token!.isCancelled, isTrue);
      expect(controller.isCancelling, isTrue);
      expect(controller.status, CudaRuntimeStatus.installing);
      runtime.pending!.completeError(LlamaStateException('Cancelled'));
      await install;
      expect(controller.status, CudaRuntimeStatus.available);
      expect(controller.error, isNull);
    },
  );

  test('failed removal retains the installation and typed error', () async {
    final failure = LlamaCppCudaRuntimeException(
      'Runtime is in use.',
      reason: LlamaCppCudaRuntimeFailure.inUse,
    );
    final runtime = FakeCudaRuntime()
      ..stored = FakeCudaRuntime.installation
      ..removeWait = Completer<void>()
      ..removeError = failure;
    final controller = runtime.createController();
    addTearDown(controller.dispose);
    await controller.ready;
    expect(controller.status, CudaRuntimeStatus.installed);

    final removing = controller.remove();
    expect(controller.status, CudaRuntimeStatus.removing);
    expect(await controller.remove(), isFalse);
    runtime.removeWait!.complete();
    expect(await removing, isFalse);
    expect(controller.status, CudaRuntimeStatus.failed);
    expect(controller.error, same(failure));
    expect(controller.failedAction, CudaRuntimeAction.remove);
    expect(controller.usableDirectory, FakeCudaRuntime.installation.directory);

    runtime.removeError = null;
    expect(await controller.remove(), isTrue);
    expect(controller.status, CudaRuntimeStatus.available);
    expect(controller.usableDirectory, isNull);
    expect(runtime.removes, 2);
  });

  test('controller disposal signals the active download token', () async {
    final runtime = FakeCudaRuntime();
    final controller = runtime.createController();
    await controller.ready;
    final install = controller.install();
    controller.dispose();
    try {
      expect(runtime.token!.isCancelled, isTrue);
    } finally {
      runtime.pending!.completeError(LlamaStateException('Cancelled'));
      await install;
    }
  });

  test('late progress after disposal cannot notify the controller', () async {
    final runtime = FakeCudaRuntime();
    final controller = runtime.createController();
    await controller.ready;
    final installing = controller.install();
    runtime.pending!.complete(FakeCudaRuntime.installation);
    await installing;
    controller.dispose();

    expect(
      () => runtime.report(LlamaCppCudaRuntimeStage.extracting),
      returnsNormally,
    );
    expect(controller.progress, isNull);
  });

  test(
    'service disposal frees the engine while cancellation is still pending',
    () async {
      final runtime = FakeCudaRuntime();
      final controller = runtime.createController();
      final engine = _CudaTestEngine();
      final service = ChatService(engine: engine, cudaRuntime: controller);
      await controller.ready;
      final install = controller.install();
      try {
        await service.dispose().timeout(const Duration(seconds: 1));
        expect(engine.disposed, isTrue);
        expect(runtime.token!.isCancelled, isTrue);
        expect(runtime.pending!.isCompleted, isFalse);
      } finally {
        runtime.pending!.completeError(LlamaStateException('Cancelled'));
        await install;
      }
    },
  );

  test('the CUDA model load waits for its first host check', () async {
    final runtime = FakeCudaRuntime()
      ..stored = FakeCudaRuntime.installation
      ..hostWait = Completer<void>();
    final engine = _CudaTestEngine();
    final service = ChatService(
      engine: engine,
      cudaRuntime: runtime.createController(),
    );
    addTearDown(service.dispose);
    final loading = service.init(cudaSettings);
    await Future<void>.delayed(Duration.zero);
    try {
      expect(runtime.checks, 1);
      expect(engine.lastModelParams, isNull);
    } finally {
      runtime.hostWait!.complete();
      await loading;
    }
    expect(
      engine.lastModelParams!.cudaRuntimeDir,
      FakeCudaRuntime.installation.directory,
    );
  });

  test(
    'a saved CUDA preference at startup falls back without being erased',
    () async {
      final runtime = FakeCudaRuntime();
      final engine = _CudaTestEngine();
      final provider = ChatProvider(
        chatService: ChatService(
          engine: engine,
          cudaRuntime: runtime.createController(),
        ),
        settingsService: MockSettingsService(),
        initialSettings: cudaSettings,
      );
      addTearDown(provider.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(runtime.checks, 0);
      expect(await provider.loadModel(), ModelLoadResult.loaded);
      expect(provider.preferredBackend, GpuBackend.cuda);
      expect(engine.lastModelParams!.preferredBackend, GpuBackend.auto);
      expect(
        provider.messages.map((message) => message.text),
        contains(contains('Using Auto for this load.')),
      );
    },
  );

  test(
    'reopening a CUDA conversation after cache removal uses Auto for that load',
    () async {
      final runtime = FakeCudaRuntime()..stored = FakeCudaRuntime.installation;
      final controller = runtime.createController();
      final engine = _CudaTestEngine();
      final provider = ChatProvider(
        chatService: ChatService(engine: engine, cudaRuntime: controller),
        settingsService: MockSettingsService(),
        initialSettings: cudaSettings,
      );
      addTearDown(provider.dispose);
      final saved = provider.activeConversationId;
      provider.createConversation();
      await provider.updatePreferredBackend(GpuBackend.cpu);
      await controller.ready;
      runtime.stored = null;
      await provider.switchConversation(saved);
      expect(provider.preferredBackend, GpuBackend.cuda);
      expect(engine.lastModelParams!.preferredBackend, GpuBackend.auto);
      expect(engine.lastModelParams!.cudaRuntimeDir, isNull);
      expect(
        provider.messages.map((message) => message.text),
        contains(contains('Using Auto for this load.')),
      );
    },
  );

  test(
    'shows a fallback reason again only in a new conversation or after a state change',
    () async {
      final runtime = FakeCudaRuntime();
      final provider = ChatProvider(
        chatService: ChatService(
          engine: _CudaTestEngine(),
          cudaRuntime: runtime.createController(),
        ),
        settingsService: MockSettingsService(),
        initialSettings: cudaSettings,
      );
      addTearDown(provider.dispose);
      int notices() => provider.messages
          .where(
            (message) => message.text.contains('Using Auto for this load.'),
          )
          .length;
      final original = provider.activeConversationId;

      for (var load = 0; load < 3; load++) {
        expect(await provider.loadModel(), ModelLoadResult.loaded);
      }
      expect(notices(), 1);
      provider.createConversation();
      expect(await provider.loadModel(), ModelLoadResult.loaded);
      expect(notices(), 1);
      await provider.switchConversation(original);
      expect(await provider.loadModel(), ModelLoadResult.loaded);
      expect(notices(), 1);

      runtime.hostError = LlamaUnsupportedException('Driver is too old.');
      expect(await provider.loadModel(), ModelLoadResult.loaded);
      expect(notices(), 2);
      runtime.hostError = null;
      runtime.stored = FakeCudaRuntime.installation;
      expect(await provider.loadModel(), ModelLoadResult.loaded);
      runtime.stored = null;
      expect(await provider.loadModel(), ModelLoadResult.loaded);
      expect(notices(), 3);
    },
  );

  test(
    'unexpected check failure allows model loading with Auto and a retry',
    () async {
      final runtime = FakeCudaRuntime()
        ..hostError = StateError('Isolate failed');
      final controller = runtime.createController();
      final engine = _CudaTestEngine();
      final service = ChatService(engine: engine, cudaRuntime: controller);
      addTearDown(service.dispose);
      await service.init(cudaSettings);
      expect(engine.lastModelParams!.preferredBackend, GpuBackend.auto);
      expect(
        service.cudaFallbackNotice,
        contains('Could not check the CUDA runtime.'),
      );
      expect(controller.status, CudaRuntimeStatus.failed);
      expect(controller.failedAction, CudaRuntimeAction.check);
      runtime.hostError = null;
      await controller.refresh();
      expect(controller.status, CudaRuntimeStatus.available);
    },
  );

  test('an unresolved module location preserves the CUDA request', () async {
    final runtime = FakeCudaRuntime()..bundled = null;
    final engine = _CudaTestEngine();
    final service = ChatService(
      engine: engine,
      cudaRuntime: runtime.createController(),
    );
    addTearDown(service.dispose);
    await service.init(cudaSettings);
    expect(engine.lastModelParams!.preferredBackend, GpuBackend.cuda);
    expect(engine.lastModelParams!.cudaRuntimeDir, isNull);
    expect(service.cudaFallbackNotice, isNull);
  });

  test(
    'bundled CUDA takes precedence and falls back if it cannot enumerate a GPU',
    () async {
      final runtime = FakeCudaRuntime()
        ..bundled = true
        ..stored = FakeCudaRuntime.installation;
      final engine = _CudaTestEngine()..bundledDevice = true;
      final service = ChatService(
        engine: engine,
        cudaRuntime: runtime.createController(),
      );
      addTearDown(service.dispose);
      await service.init(cudaSettings);
      expect(engine.lastModelParams!.preferredBackend, GpuBackend.cuda);
      expect(engine.lastModelParams!.cudaRuntimeDir, isNull);
      expect(service.cudaFallbackNotice, isNull);
      engine.bundledDevice = false;
      await service.init(cudaSettings);
      expect(engine.lastModelParams!.preferredBackend, GpuBackend.auto);
      expect(service.cudaFallbackNotice, contains('bundled CUDA runtime'));
      expect(runtime.checks, 0);
    },
  );

  test(
    'the next explicit CUDA GGUF load receives the installed path',
    () async {
      final runtime = FakeCudaRuntime();
      final controller = runtime.createController();
      final engine = MockLlamaEngine();
      final service = ChatService(engine: engine, cudaRuntime: controller);
      addTearDown(service.dispose);

      const settings = ChatSettings(modelPath: 'model.gguf', gpuLayers: 99);
      await service.init(settings);
      final activeParams = engine.lastModelParams;
      expect(activeParams!.cudaRuntimeDir, isNull);
      await controller.ready;
      final installing = controller.install();
      final failure = LlamaCppCudaRuntimeException(
        'Network error',
        reason: LlamaCppCudaRuntimeFailure.network,
      );
      runtime.pending!.completeError(failure);
      await installing;
      expect(controller.status, CudaRuntimeStatus.failed);
      expect(controller.error, same(failure));
      expect(controller.failedAction, CudaRuntimeAction.install);

      final retry = controller.install();
      runtime.pending!.complete(FakeCudaRuntime.installation);
      await retry;
      expect(controller.status, CudaRuntimeStatus.installed);
      expect(engine.lastModelParams, same(activeParams));

      final cuda = settings.copyWith(preferredBackend: GpuBackend.cuda);
      await service.init(cuda);
      expect(engine.lastModelParams!.preferredBackend, GpuBackend.cuda);
      expect(
        engine.lastModelParams!.cudaRuntimeDir,
        FakeCudaRuntime.installation.directory,
      );

      await service.init(cuda.copyWith(gpuLayers: 0));
      expect(engine.lastModelParams!.cudaRuntimeDir, isNull);
      await service.init(settings);
      expect(engine.lastModelParams!.cudaRuntimeDir, isNull);
      await service.init(cuda.copyWith(modelPath: 'model.litertlm'));
      expect(engine.lastModelParams, isA<LiteRtLmModelParams>());
      expect(engine.lastModelParams!.cudaRuntimeDir, isNull);
    },
  );
}

class _CudaTestEngine extends MockLlamaEngine {
  bool disposed = false;
  bool bundledDevice = false;

  @override
  Future<List<GpuDeviceInfo>> listGpuDevices({
    List<GpuBackend> probeBackends = const [],
  }) async => [
    if (bundledDevice && probeBackends.contains(GpuBackend.cuda))
      const GpuDeviceInfo(
        backend: GpuBackend.cuda,
        mainGpu: 0,
        name: 'CUDA0',
        description: 'Test GPU',
        deviceId: '0',
        type: GpuDeviceType.discreteGpu,
        memoryFreeBytes: 0,
        memoryTotalBytes: 0,
      ),
  ];

  @override
  Future<void> dispose() async {
    disposed = true;
    await super.dispose();
  }
}
