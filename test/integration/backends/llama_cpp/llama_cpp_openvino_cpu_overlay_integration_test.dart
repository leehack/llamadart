@TestOn('vm')
@Tags(['local-only'])
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_openvino_resolver.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

void main() {
  final overlay =
      Platform.environment['LLAMADART_OPENVINO_CPU_PLUGIN_SIDECAR_DIR'];
  test(
    'private OpenVINO CPU overlay decodes and stays out of auto selection',
    () async {
      expect(Platform.isLinux && Abi.current() == Abi.linuxX64, isTrue);
      final scratch = Directory.systemTemp.createTempSync('openvino-cpu-');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final modelFile = writeSyntheticLlamaGguf('${scratch.path}/llama.gguf');
      final resolver = LlamaCppOpenVinoResolver(
        device: llama_dart_openvino_device.LLAMA_DART_OPENVINO_DEVICE_CPU,
        inspectRuntime: () {
          final core = LlamaCppOpenVinoResolver.inspectBoundRuntime();
          return (
            admitted: core.admitted,
            hasExitTeardown: core.hasExitTeardown,
            hasBarrier: core.hasBarrier,
            api: core.api,
            moduleDirectory: overlay,
          );
        },
      );
      final service = LlamaCppService(openVinoResolver: resolver)
        ..initializeBackend();
      addTearDown(service.dispose);
      final probe = resolver.probe();
      expect(
        probe.status,
        LlamaCppOpenVinoStatus.available,
        reason: probe.unsupportedReason,
      );
      expect(probe.openvinoVersion, startsWith('2026.4.1'));
      expect(probe.deviceDescription, isNotNull);

      const params = ModelParams(
        device: ComputeDevice.npu,
        contextSize: 64,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      );
      final privateModel = service.loadModel(modelFile.path, params);
      final context = service.createContext(privateModel, params);
      final prompt = service.tokenize(privateModel, 'hello', true);
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      final tokens = await service
          .generateFromTokens(
            context,
            prompt,
            const GenerationParams(temp: 0, maxTokens: 4, ignoreEos: true),
            cancel.address,
          )
          .expand((batch) => batch)
          .toList();
      expect(tokens, hasLength(4));
      service.freeContext(context);
      service.freeModel(privateModel);

      final autoParams = params.copyWith(device: ComputeDevice.auto);
      final autoModel = service.loadModel(modelFile.path, autoParams);
      final autoContext = service.createContext(autoModel, autoParams);
      expect(
        service.getLoadReport(autoContext)!.backendName,
        isNot(contains('OpenVINO')),
      );
      expect(
        service.getAvailableBackendInfo(),
        everyElement(isNot(contains('OpenVINO'))),
      );
      expect(
        service
            .listGpuDevices(probeBackends: const [])
            .map((device) => device.name),
        everyElement(isNot(contains('OpenVINO'))),
      );
      service.freeContext(autoContext);
      service.freeModel(autoModel);
    },
    skip: overlay == null
        ? 'Provide the matched Linux x64 CPU plugin overlay.'
        : false,
  );
}
