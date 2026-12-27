import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const modelAsset = String.fromEnvironment('MOBILE_SETUP_CPU_ASSET');
  const control = bool.fromEnvironment('MOBILE_SETUP_CONTROL');
  const imageAbsent = bool.fromEnvironment('MOBILE_SETUP_IMAGE_ABSENT');
  const expectedPackaging = String.fromEnvironment('MOBILE_SETUP_PACKAGING');
  const verifyLaterLiteRtLoad = bool.fromEnvironment(
    'MOBILE_SETUP_LOAD_LITERT',
  );

  testWidgets('mobile runtime setup and optional CPU generation', (
    tester,
  ) async {
    expect(Platform.isAndroid || Platform.isIOS, isTrue);
    if (control) {
      expect(modelAsset, isNotEmpty);
      await _writeEvidence(binding, {
        'mode': 'control',
        'cpu_generation': await _cpuEvidence(modelAsset),
      });
      return;
    }
    final android = Platform.isAndroid;
    final liteBefore = android && _liteRtMapped();
    if (android) expect(liteBefore, isFalse);

    final report = await collectLlamaRuntimeSetupReport();
    final liteAfter = android && _liteRtMapped();
    if (android) expect(liteAfter, isFalse);
    expect(report.operatingSystem, Platform.operatingSystem);
    expect(report.scope, 'mobile_app_setup');
    expect(report.runtimes.map((runtime) => runtime.name), [
      'llama_cpp',
      'litert_lm',
      'stable_diffusion',
    ]);
    final [llama, lite, image] = report.runtimes;
    expect(llama.loadCode, 'SURFACE_OBSERVED');
    if (expectedPackaging.isNotEmpty) {
      expect(llama.packaging, expectedPackaging);
    }
    if (android || report.isSimulator == true) {
      expect(llama.defaultBackend, 'cpu');
    }
    if (lite.publication == 'published') {
      expect(lite.loadCode, android ? 'NOT_CHECKED' : 'SURFACE_OBSERVED');
      if (android && verifyLaterLiteRtLoad) {
        expect(lite.packaging, 'extracted_jnilibs');
      }
    }
    if (imageAbsent) {
      expect(image.loadCode, 'NOT_INSTALLED');
      expect(image.packaging, 'not_installed');
    } else if (image.publication == 'published') {
      expect(
        image.loadCode,
        anyOf('SURFACE_OBSERVED', 'CPU_ISA_UNSUPPORTED', 'NOT_INSTALLED'),
      );
    }
    for (final output in [jsonEncode(report.toJson()), report.toText()]) {
      expect(
        output,
        isNot(
          contains(
            RegExp(r'/data/app/|/var/containers/|SIMULATOR_UDID|dlopen failed'),
          ),
        ),
      );
    }
    expect(
      report.runtimes.map((runtime) => runtime.gpuUsability),
      isNot(contains('available')),
    );
    final data = <String, Object?>{
      'mode': 'report_first',
      'setup_report': report.toJson(),
      if (android) ...{
        'litert_mapped_before_report': liteBefore,
        'litert_mapped_after_report': liteAfter,
      },
    };
    await _writeEvidence(binding, data);

    if (modelAsset.isNotEmpty) {
      data['cpu_generation'] = await _cpuEvidence(modelAsset);
    }
    if (android && verifyLaterLiteRtLoad) {
      final library = DynamicLibrary.open('libLiteRtLm.so');
      try {
        expect(library.providesSymbol('litert_lm_get_api_version'), isTrue);
        expect(_liteRtMapped(), isTrue);
        final resident = (await collectLlamaRuntimeSetupReport()).runtimes[1];
        expect(resident.loadCode, 'SURFACE_OBSERVED');
        data['litert_loaded_after_report'] = true;
        data['litert_c_api'] = resident.cApiVersion;
      } finally {
        library.close();
      }
    }
    await _writeEvidence(binding, data);
  });
}

Future<Map<String, String>> _cpuEvidence(String asset) async {
  final result = await _generateOnCpu(asset);
  return {
    'output_sha256': sha256.convert(utf8.encode(result.output)).toString(),
    'placement': result.placement,
  };
}

bool _liteRtMapped() => File('/proc/self/maps').readAsLinesSync().any(
  (line) => RegExp(r'/libLiteRtLm\.so(?: \(deleted\))?$').hasMatch(line),
);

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

Future<({String output, String placement})> _generateOnCpu(String asset) async {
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
    final output = await engine
        .generate(
          'Once upon a time',
          params: const GenerationParams(
            maxTokens: 16,
            temp: 0,
            topK: 1,
            seed: 17,
          ),
        )
        .join();
    expect(output, isNotEmpty);
    return (
      output: output,
      placement: '$backend/$gpuLayers/${state.contextConfigDigest}',
    );
  } finally {
    await engine.dispose();
    await directory.delete(recursive: true);
  }
}
