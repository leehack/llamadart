@TestOn('vm')
@Tags(['local-only'])
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_backend.dart';
import 'package:test/test.dart';

const _invalidSetting = 'GGML_OPENVINO_LLAMADART_INVALID_TEST';

void main() {
  final env = Platform.environment;
  final phase = env['LLAMADART_OPENVINO_PHASE'];
  final modelPath = env['LLAMADART_OPENVINO_MODEL'];
  final cacheDir = env['LLAMADART_OPENVINO_CACHE'];
  final oraclePath = env['LLAMADART_OPENVINO_ORACLE'];

  test(
    'qualifies explicit OpenVINO NPU against greedy token controls',
    () async {
      expect(Platform.isLinux && Abi.current() == Abi.linuxX64, isTrue);
      final backend = NativeLlamaBackend();
      addTearDown(backend.dispose);
      final params = LlamaCppModelParams(
        device: ComputeDevice.npu,
        openVinoCacheDir: cacheDir,
        contextSize: 512,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      );
      final probe = await probeLlamaCppOpenVino(cacheDir: cacheDir);
      print(
        jsonEncode({
          'phase': phase,
          'status': probe.status.name,
          'openvino_version': probe.openvinoVersion,
          'npu_driver_version': probe.npuDriverVersion,
          'device_description': probe.deviceDescription,
          'detail': probe.detail,
        }),
      );
      if (phase == 'invalid-setting') {
        expect(probe.status, LlamaCppOpenVinoStatus.invalidSetting);
        expect(probe.detail, _invalidSetting);
        await expectLater(
          backend.modelLoad(modelPath!, params),
          throwsA(
            isA<LlamaOpenVinoUnsupportedException>()
                .having((error) => error.status, 'worker status', probe.status)
                .having(
                  (error) => error.detail,
                  'worker detail',
                  _invalidSetting,
                ),
          ),
        );
        return;
      }

      expect(probe.isAvailable, isTrue, reason: probe.unsupportedReason);
      final cache = Directory(cacheDir!);
      expect(
        await cache.list().isEmpty,
        phase == 'cold',
        reason:
            'Use an empty cache for the cold pass and reuse it for the warm pass.',
      );
      final oracle =
          jsonDecode(File(oraclePath!).readAsStringSync())
              as Map<String, dynamic>;
      final modelDigest = await sha256.bind(File(modelPath!).openRead()).first;
      expect(modelDigest.toString(), oracle['model_sha256']);
      final prompt = (oracle['prompt_tokens'] as List).cast<int>();
      final expected = (oracle['completion_tokens'] as List).cast<int>();
      expect(prompt, isNotEmpty);
      expect(expected, hasLength(16));

      const greedy = GenerationParams(temp: 0, seed: 1, maxTokens: 16);
      final watch = Stopwatch()..start();
      final model = await backend.modelLoad(modelPath, params);
      final context = await backend.contextCreate(model, params);
      final loadMs = watch.elapsedMilliseconds;
      final report = (await backend.getLoadReport(context))!;
      expect(report.device, ComputeDevice.npu);
      expect(report.backendName, 'OpenVINO (NPU)');

      final unsupported = throwsA(isA<LlamaUnsupportedException>());
      await expectLater(
        backend.contextCreate(model, params.copyWith(maxParallelSequences: 2)),
        unsupported,
      );
      await expectLater(backend.embed(context, 'text'), unsupported);
      await expectLater(
        backend.rerank(context, 'query', ['document']),
        unsupported,
      );
      await expectLater(
        backend
            .generateFromTokens(
              context,
              prompt,
              const GenerationParams(speculativeDecoding: true),
            )
            .toList(),
        unsupported,
      );
      watch.reset();
      final actual = await backend
          .generateFromTokens(context, prompt, greedy)
          .expand((batch) => batch)
          .toList();
      final generationMs = watch.elapsedMilliseconds;
      await backend.contextFree(context);
      await backend.modelFree(model);

      final cpuParams = params.copyWith(
        device: ComputeDevice.cpu,
        clearOpenVinoCacheDir: true,
      );
      final cpuModel = await backend.modelLoad(modelPath, cpuParams);
      final cpuContext = await backend.contextCreate(cpuModel, cpuParams);
      final cpu = await backend
          .generateFromTokens(cpuContext, prompt, greedy)
          .expand((batch) => batch)
          .toList();
      await backend.contextFree(cpuContext);
      await backend.modelFree(cpuModel);
      print(
        jsonEncode({
          'phase': phase,
          'model_sha256': modelDigest.toString(),
          'load_ms': loadMs,
          'generation_ms': generationMs,
          'npu_tokens': actual,
          'dart_cpu_tokens': cpu,
          'upstream_tokens': expected,
        }),
      );
      expect(
        cpu,
        expected,
        reason: 'Dart CPU must match the pinned upstream control.',
      );
      expect(
        actual,
        expected,
        reason: 'OpenVINO NPU must match the pinned upstream control.',
      );
      expect(
        await cache.list().isEmpty,
        isFalse,
        reason: 'The run must produce or reuse a compiled cache.',
      );
    },
    skip:
        phase == null ||
            modelPath == null ||
            cacheDir == null ||
            (phase != 'invalid-setting' && oraclePath == null)
        ? 'Use openvino-npu-smoke with the Intel hardware and oracle prerequisites.'
        : false,
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
