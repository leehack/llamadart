@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _probe = 'LLAMADART_LOAD_LOG_PROBE';
const _privateDirectory = '3136-private-load-directory';
const _modelName = 'invalid-model.gguf';
const _loraName = 'missing-lora.gguf';
const _projectorName = 'invalid-projector.gguf';

void main() {
  test('native load failures log basenames without their directory', () async {
    if (Platform.environment.containsKey(_probe)) {
      _triggerLoadFailures();
      return;
    }

    final result = await Process.run(
      Platform.resolvedExecutable,
      [
        'test',
        '-p',
        'vm',
        'test/unit/backends/llama_cpp/llama_cpp_native_load_logging_test.dart',
      ],
      environment: {_probe: '1'},
    );
    final log = result.stderr as String;
    expect(result.exitCode, 0, reason: '${result.stdout}\n$log');
    expect(log, contains(_modelName));
    expect(log, contains(_loraName));
    expect(log, contains(_projectorName));
    expect(log, isNot(contains(_privateDirectory)));
  });
}

void _triggerLoadFailures() {
  final temp = Directory.systemTemp.createTempSync('3136-load-logging-');
  addTearDown(() => temp.deleteSync(recursive: true));
  final private = Directory(path.join(temp.path, _privateDirectory))
    ..createSync();
  final invalidModel = File(path.join(private.path, _modelName))
    ..writeAsStringSync('GGUF');
  final invalidProjector = File(path.join(private.path, _projectorName))
    ..writeAsStringSync('GGUF');
  final modelPath = writeSyntheticLlamaGguf(
    path.join(temp.path, 'valid.gguf'),
  ).path;
  const params = ModelParams(
    gpuLayers: 0,
    contextSize: 64,
    numberOfThreads: 2,
    numberOfThreadsBatch: 2,
  );
  final service = LlamaCppService()..initializeBackend();
  addTearDown(service.dispose);
  service.setLogLevel(LlamaLogLevel.info);
  final failsToLoad = throwsA(isA<LlamaModelException>());
  expect(
    () => service.loadModel(invalidModel.path, params),
    throwsA(
      isA<Exception>().having(
        (error) => error.toString(),
        'message',
        contains('Failed to load model'),
      ),
    ),
  );
  final model = service.loadModel(modelPath, params);
  final context = service.createContext(model, params);
  expect(
    () => service.handleLora(
      context,
      path.join(private.path, _loraName),
      1,
      'set',
    ),
    failsToLoad,
  );
  expect(
    () => service.createMultimodalContext(model, invalidProjector.path),
    failsToLoad,
  );
}
