import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';

import 'synthetic_embedding_gguf.dart';

void main(List<String> args) {
  final directory = args[0];
  final level = LlamaLogLevel.values.byName(args[1]);
  LlamaLogger.instance
    ..setLevel(level)
    ..setHandler((record) => stderr.writeln(record));
  final calls = LlamaCppObjectCalls.resolve(isWindows: Platform.isWindows);
  final service = LlamaCppService(objectCalls: calls)
    ..setLogLevel(level)
    ..initializeBackend();

  try {
    final modelFile = writeSyntheticLlamaGguf('$directory/model.gguf');
    final model = service.loadModel(
      modelFile.path,
      const ModelParams(
        gpuLayers: 0,
        contextSize: 64,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );

    void checkFailure(String kind, File file) {
      if (!file.existsSync()) throw StateError('Fixture should exist');
      try {
        service.createMultimodalContext(model, file.path, imageMaxTokens: 256);
      } on LlamaModelException catch (error) {
        stdout.writeln('$kind: ${error.details}');
        final rendered = error.toString();
        if (rendered.contains(file.path) ||
            rendered.contains('b5-secret-marker-$kind')) {
          throw StateError('The projector error disclosed the path argument');
        }
        return;
      }
      throw StateError('Expected a typed projector read error');
    }

    if (!Platform.isWindows) {
      final unreadable = writeSyntheticProjectorGguf(
        '$directory/b5-secret-marker-unreadable.gguf',
        'lfm2',
      );
      final chmod = Process.runSync('chmod', ['000', unreadable.path]);
      if (chmod.exitCode != 0) throw StateError('Cannot set test permissions');
      var accessDenied = false;
      try {
        unreadable.openSync().closeSync();
      } on FileSystemException {
        accessDenied = true;
      }
      if (accessDenied) {
        checkFailure('unreadable', unreadable);
      } else {
        stdout.writeln('unreadable: permissions did not restrict this process');
      }
      unreadable.deleteSync();
    }

    final invalid = File('$directory/b5-secret-marker-invalid.gguf')
      ..writeAsStringSync('invalid projector');
    checkFailure('invalid', invalid);

    final missingFile = File('$directory/b5-secret-marker-missing.gguf');
    if (missingFile.existsSync()) throw StateError('Fixture should be missing');
    final missing = missingFile.path.toNativeUtf8();
    try {
      final probe = calls.requireImageTokenBudget();
      final status = probe.supports(missing.cast(), 0, 256);
      final message = calls.failures.barrier?.caughtException();
      stdout.writeln('missing: $status $message');
    } finally {
      malloc.free(missing);
    }
  } finally {
    service.dispose();
  }
}
