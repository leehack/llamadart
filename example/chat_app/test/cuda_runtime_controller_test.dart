import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/models/chat_settings.dart';
import 'package:llamadart_chat_example/services/chat_service.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_controller.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_platform.dart';

import 'mocks.dart';
import 'support/fake_cuda_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the browser factory has no runtime controller', () {
    expect(createCudaRuntimeController(), isNull);
  }, skip: !kIsWeb);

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

      final stopping = controller.stopDownload();
      expect(runtime.token!.isCancelled, isTrue);
      expect(controller.isCancelling, isTrue);
      expect(controller.status, CudaRuntimeStatus.installing);
      runtime.pending!.completeError(LlamaStateException('Cancelled'));
      await stopping;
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
