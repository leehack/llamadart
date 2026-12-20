@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:path_provider/path_provider.dart';

const _modelName = 'Qwen3-0.6B-Q4_0.gguf';
const _modelSha =
    '33bcc57074ec7b6eada5a90651ee546ec0c2b271002c22baf9f1b2dd1e8f75cb';
const _modelBytes = 382156480;
const _prompt =
    '<|im_start|>user\n'
    'What is the capital of France? Answer with the city name only.'
    '<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Android llama.cpp Hexagon qualification', (tester) async {
    expect(Platform.isAndroid, isTrue);
    final cache = await getTemporaryDirectory();
    final assets = '${cache.path}/hexagon-$pid';
    final device = await _readJson(
      File('${cache.path}/hexagon-device-$pid.json'),
    );
    expect(device['device'], device['expected_device']);
    final (soc, skeleton) = switch (device['expected_device']) {
      'e1q' => ('SM8650', 'libggml-htp-v75.so'),
      'pa3q' => ('SM8750', 'libggml-htp-v79.so'),
      'caiman' => (null, null),
      _ => throw StateError('Unknown Hexagon qualification device'),
    };
    if (soc != null) {
      expect((device['soc_model'] as String).toUpperCase(), contains(soc));
    } else {
      expect((device['soc_manufacturer'] as String).toLowerCase(), 'google');
    }

    final model = File('${cache.path}/$_modelName');
    expect(await model.length(), _modelBytes);
    expect(await _digest(model), _modelSha);
    final manifest = await _readJson(File('$assets/hexagon-assets.json'));
    final expectedDigests = manifest['files'] as Map;
    final nativeDir = device['native_directory'];
    final hostDigests = <String, String>{};
    for (final name in ['libllamadart.so', 'libggml-hexagon.so']) {
      final digest = await _digest(File('$nativeDir/$name'));
      expect(digest, expectedDigests[name], reason: name);
      hostDigests[name] = digest;
    }
    final receipt = <String, Object?>{
      for (final key in [
        'device',
        'device_model',
        'device_build',
        'android_api',
        'soc_model',
        'soc_manufacturer',
      ])
        key: device[key],
      'apk_sha256': await _digest(File(device['apk'] as String)),
      'model_sha256': _modelSha,
      'host_sha256': hostDigests,
    };
    _record('verified', receipt);

    await LlamaLogging.configure(
      level: LlamaLogLevel.info,
      nativeLevel: LlamaLogLevel.info,
    );
    final cpu = await _generate(model, ComputeDevice.cpu);
    _record('cpu', {'backend': cpu.backend, 'text': cpu.text});
    expect(cpu.text, 'paris');

    final probe = await probeLlamaCppHexagon(hexagonAssetsDir: assets);
    _record('probe', {
      'status': probe.status.name,
      'device': probe.deviceName,
      'reason': probe.unsupportedReason,
      'verified_skeletons': probe.verifiedSkeletons,
    });
    if (skeleton == null) {
      expect(probe.status, LlamaCppHexagonStatus.missingFastRpc);
      final engine = LlamaEngine(LlamaBackend());
      try {
        await expectLater(
          engine.setModel(
            LlamaModel(ModelSource.path(model.path)),
            params: _params(ComputeDevice.npu, assets),
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.toString(),
              'message',
              contains('libcdsprpc.so'),
            ),
          ),
        );
      } finally {
        await engine.dispose();
      }
      _record('pass', {'refusal': 'LlamaUnsupportedException'});
      return;
    }

    expect(probe.status, LlamaCppHexagonStatus.available);
    expect(probe.deviceName, 'HTP0');
    expect(probe.verifiedSkeletons, contains(skeleton));
    final npu = await _generate(model, ComputeDevice.npu, assets);
    _record('htp', {'backend': npu.backend, 'text': npu.text});
    expect(npu.text, cpu.text);
    _record('pass', {'backend': npu.backend, 'text': npu.text});
  });
}

LlamaCppModelParams _params(ComputeDevice device, String? assets) =>
    LlamaCppModelParams(
      device: device,
      hexagonAssetsDir: assets,
      gpuLayers: device == ComputeDevice.cpu ? 0 : 99,
      contextSize: 512,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    );

Future<({String backend, String text})> _generate(
  File model,
  ComputeDevice device, [
  String? assets,
]) async {
  final engine = LlamaEngine(LlamaBackend());
  try {
    await engine.setModel(
      LlamaModel(ModelSource.path(model.path)),
      params: _params(device, assets),
    );
    final report = await engine.getLoadReport();
    expect(report, isNotNull);
    expect(report!.runtime, LlamaRuntime.llamaCpp);
    expect(report.requestedDevice, device);
    expect(report.device, device);
    expect(report.isProvisional, isFalse);
    if (device == ComputeDevice.npu) {
      expect(report.backendName, 'Hexagon (HTP0)');
      expect(report.gpuLayers, greaterThan(0));
    } else {
      expect(report.gpuLayers, 0);
    }
    final text = await engine
        .generate(
          _prompt,
          params: const GenerationParams(
            maxTokens: 16,
            temp: 0,
            seed: 1,
            penalty: 1,
            reusePromptPrefix: false,
          ),
        )
        .join();
    expect(text.trim(), isNotEmpty);
    return (
      backend: report.backendName,
      text: text.trim().toLowerCase().replaceFirst(RegExp(r'[.!]$'), ''),
    );
  } finally {
    await engine.dispose();
  }
}

Future<Map<String, dynamic>> _readJson(File file) async =>
    jsonDecode(await file.readAsString()) as Map<String, dynamic>;

Future<String> _digest(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

void _record(String phase, Map<String, Object?> fields) {
  // DDP captures Flutter stdout in logcat even if a later assertion fails.
  // ignore: avoid_print
  print('HEXAGON_QUALIFICATION ${jsonEncode({'phase': phase, ...fields})}');
}
