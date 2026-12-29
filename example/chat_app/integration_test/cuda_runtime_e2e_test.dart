@Tags(['local-only'])
@Timeout(Duration(minutes: 15))
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/models/chat_settings.dart';
import 'package:llamadart_chat_example/providers/chat_provider.dart';
import 'package:llamadart_chat_example/services/chat_service.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_controller.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_platform.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const cache = String.fromEnvironment('CHAT_CUDA_TEST_CACHE');
  const model = String.fromEnvironment('CHAT_CUDA_TEST_MODEL');
  const remove = bool.fromEnvironment('CHAT_CUDA_TEST_REMOVE');
  const bundled = bool.fromEnvironment('CHAT_CUDA_TEST_BUNDLED');

  testWidgets('downloads, uses and removes CUDA in separate processes', (
    tester,
  ) async {
    expect(
      cache,
      isNotEmpty,
      reason: 'Supply a dedicated test cache directory.',
    );
    expect(model, isNotEmpty, reason: 'Supply a small local GGUF model.');
    if (!remove) {
      expect(await Directory(cache).exists(), isFalse);
    }
    final controller = createCudaRuntimeController(directory: cache)!;
    final service = ChatService(cudaRuntime: controller);
    addTearDown(service.dispose);
    await controller.ready;
    expect(controller.error, isNull);

    const settings = ChatSettings(
      modelPath: model,
      contextSize: 512,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
      gpuLayers: 99,
      preferredBackend: GpuBackend.cuda,
    );
    if (bundled) {
      expect(controller.bundled, isTrue);
      expect(controller.canInstall, isFalse);
      expect(controller.installation, isNull);
    }
    if (remove) {
      expect(controller.status, CudaRuntimeStatus.installed);
      expect(await controller.remove(), isTrue);
      expect(controller.status, CudaRuntimeStatus.available);
      expect(controller.installation, isNull);
      debugPrint('Removed the CUDA installation in a fresh process.');
      SharedPreferences.setMockInitialValues({});
      final provider = ChatProvider(
        chatService: service,
        initialSettings: settings,
      );
      addTearDown(provider.dispose);
      final saved = provider.activeConversationId;
      provider.createConversation();
      await provider.updatePreferredBackend(GpuBackend.cpu);
      await provider.switchConversation(saved);
      expect(provider.isLoaded, isTrue, reason: provider.error);
      expect(provider.preferredBackend, GpuBackend.cuda);
      expect(service.cudaFallbackNotice, contains('Using Auto for this load.'));
      debugPrint(
        'Reopened the saved CUDA conversation on ${provider.activeBackend}. ${service.cudaFallbackNotice}',
      );
      return;
    }

    if (!bundled) {
      expect(controller.status, CudaRuntimeStatus.available);
      debugPrint(controller.download.licenseNotice);
      debugPrint('Downloading ${controller.download.sizeInBytes} bytes.');
      await controller.install();
      expect(controller.error, isNull);
      expect(controller.status, CudaRuntimeStatus.installed);
      final installation = controller.installation!;
      debugPrint(
        'Installed ${installation.nativeTag}, ${installation.sizeInBytes} bytes.',
      );
    }

    await service.engine.getAvailableBackends();
    await service.init(settings);
    expect(service.cudaFallbackNotice, isNull);
    final backend = await service.engine.getBackendName();
    final layers = await service.engine.getResolvedGpuLayers();
    expect(backend, contains('CUDA'));
    expect(layers, greaterThan(0));
    final output = await service.engine
        .generate(
          'Once upon a time',
          params: const GenerationParams(maxTokens: 24, temp: 0, seed: 1),
        )
        .join();
    expect(output.trim(), isNotEmpty);
    debugPrint('Backend $backend, offloaded layers $layers, output $output');

    if (bundled) {
      expect(await Directory(cache).exists(), isFalse);
      debugPrint('Bundled CUDA generated with no downloaded runtime cache.');
      return;
    }

    expect(await controller.remove(), isFalse);
    expect(
      controller.error,
      isA<LlamaCppCudaRuntimeException>().having(
        (error) => error.reason,
        'reason',
        LlamaCppCudaRuntimeFailure.inUse,
      ),
    );
    debugPrint('Removal while loaded returned inUse.');
  }, skip: !Platform.isWindows || cache.isEmpty);
}
