import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const modelAsset = String.fromEnvironment('MOBILE_SETUP_CPU_ASSET');
  const control = bool.fromEnvironment('MOBILE_SETUP_SKIP_REPORT');

  testWidgets('mobile runtime setup and optional CPU load', (tester) async {
    expect(Platform.isAndroid || Platform.isIOS, isTrue);
    final data = <String, Object?>{};
    if (!control) {
      final report = await collectLlamaRuntimeSetupReport();
      expect(report.operatingSystem, Platform.operatingSystem);
      expect(report.scope, 'mobile_app_setup');
      expect(report.runtimes.map((runtime) => runtime.name), [
        'llama_cpp',
        'litert_lm',
        'stable_diffusion',
      ]);
      final llama = report.runtimes.first;
      expect(llama.loadCode, 'SURFACE_OBSERVED');
      if (Platform.isAndroid || report.isSimulator == true) {
        expect(llama.defaultBackend, 'cpu');
      }
      final lite = report.runtimes[1];
      if (lite.publication == 'published') {
        expect(lite.loadCode, 'SURFACE_OBSERVED');
      }
      final image = report.runtimes.last;
      if (image.publication == 'published') {
        expect(
          image.loadCode,
          anyOf('SURFACE_OBSERVED', 'CPU_ISA_UNSUPPORTED'),
        );
      }
      for (final output in [jsonEncode(report.toJson()), report.toText()]) {
        expect(
          output,
          isNot(
            contains(
              RegExp(
                r'/data/app/|/var/containers/|SIMULATOR_UDID|dlopen failed',
              ),
            ),
          ),
        );
      }
      expect(
        report.runtimes.map((runtime) => runtime.gpuUsability),
        isNot(contains('available')),
      );
      data['setup_report'] = report.toJson();
      await _writeEvidence(binding, data);
    }

    data['cpu_load'] = modelAsset.isEmpty
        ? 'not_run'
        : await _loadCpuModel(modelAsset);
    await _writeEvidence(binding, data);
  });
}

Future<void> _writeEvidence(
  IntegrationTestWidgetsFlutterBinding binding,
  Map<String, Object?> data,
) async {
  final output = jsonEncode(data);
  binding.reportData = data;
  debugPrintSynchronously('LLAMADART_MOBILE_SETUP $output');
  final base = Platform.isAndroid
      ? (await getExternalStorageDirectory())!
      : await getApplicationDocumentsDirectory();
  final directory = Directory('${base.path}/validation/runs/mobile-setup');
  await directory.create(recursive: true);
  await File('${directory.path}/mobile-setup.json').writeAsString(output);
}

Future<Map<String, Object?>> _loadCpuModel(String asset) async {
  final directory = await (await getTemporaryDirectory()).createTemp(
    'setup-cpu-',
  );
  final engine = LlamaEngine(LlamaBackend());
  try {
    final bytes = await rootBundle.load(asset);
    final model = await File('${directory.path}/fixture.gguf').writeAsBytes(
      bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
    );
    await engine.setModel(
      LlamaModel(ModelSource.path(model.path)),
      params: const ModelParams(
        device: ComputeDevice.cpu,
        contextSize: 128,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    final backend = (await engine.getBackendName()).toLowerCase();
    final gpuLayers = await engine.getResolvedGpuLayers();
    final state = await engine.stateIdentity();
    expect(backend, 'cpu');
    expect(gpuLayers, 0);
    expect(state.contextSize, greaterThan(0));
    return {
      'backend': backend,
      'gpu_layers': gpuLayers,
      'context_size': state.contextSize,
      'context_configuration': state.contextConfigDigest,
    };
  } finally {
    await engine.dispose();
    await directory.delete(recursive: true);
  }
}
