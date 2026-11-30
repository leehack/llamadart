// Synthetic C API dispatch only; no model or device qualification.
import 'dart:convert';
import 'dart:ffi';

import 'package:llamadart/llamadart.dart';
// ignore: implementation_imports
import 'package:llamadart/src/backends/litert_lm/litert_lm_service.dart';
import 'package:llamadart_validation/src/s24_litert_params.dart';

Future<void> main(List<String> args) async {
  final library = DynamicLibrary.open(args[1]);
  int count(String name) =>
      library.lookupFunction<Int Function(), int Function()>('fixture_$name')();
  final warnings = <String>[];
  await LlamaLogging.configure(
    level: LlamaLogLevel.info,
    handler: (entry) => warnings.add(entry.message),
  );
  final device = switch (args[0]) {
    'cpu' || 'cpu-dispatch' => ComputeDevice.cpu,
    'auto' => ComputeDevice.auto,
    _ => ComputeDevice.gpu,
  };
  final publicParams = s24LiteRtPublicParams(device, cacheDir: args[3]);
  final params = switch (args[0]) {
    'gpu-threads' => publicParams.copyWith(numberOfThreads: 4),
    'gpu-prefill' => LiteRtLmModelParams(device: device, prefillChunkSize: 32),
    'cpu-dispatch' => LiteRtLmModelParams(
      device: device,
      dispatchLibDir: '/fixture/dispatch',
    ),
    _ => publicParams,
  };
  final service = LiteRtLmService(useTempCacheDir: false);
  Object? failure;
  var loaded = false;
  var tokens = 0;
  try {
    if (!service.reportsFinishReasons()) {
      throw StateError('Default discovery did not select the v1 fixture');
    }
    final model = await service.loadModel(args[2], params);
    loaded = true;
    tokens = (await service.tokenize(model, 'hello', false)).length;
  } on Object catch (error) {
    failure = error;
  } finally {
    service.dispose();
  }
  print(
    jsonEncode({
      'route': args[0],
      'threads': params.numberOfThreads,
      'loaded': loaded,
      'typed_unsupported': failure is LlamaUnsupportedException,
      'error': failure?.toString(),
      'attempts': count('public_engine_attempts'),
      'gpu_refusals': count('public_gpu_refusals'),
      'cpu_creates': count('public_cpu_creates'),
      'tokens': tokens,
      'live': count('live'),
      'warnings': warnings,
    }),
  );
}
