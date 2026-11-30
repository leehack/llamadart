import 'dart:io';

import 'package:llamadart/llamadart.dart';

/// Evaluates exactly N supplied IDs on a native CPU GGUF context.
Future<void> main(List<String> args) async {
  final count = args.length == 2 ? int.tryParse(args[1]) : null;
  if (count == null || count <= 0) {
    stderr.writeln(
      'Usage: dart run bin/llamadart_token_prefill_example.dart <model.gguf> <token-count>',
    );
    exitCode = 64;
    return;
  }

  final engine = await LlamaEngine.load(
    LlamaModel(ModelSource.path(args.first)),
    params: ModelParams(
      preferredBackend: GpuBackend.cpu,
      gpuLayers: 0,
      contextSize: count,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    ),
  );
  try {
    if (!(await engine.capabilities).supportsTokenPromptGeneration) {
      throw LlamaUnsupportedException(
        'Load a native llama.cpp decoder-only GGUF.',
      );
    }
    final id = (await engine.tokenize(' hello', addSpecial: false)).last;
    await engine
        .generateFromTokens(
          List<int>.filled(count, id),
          params: const GenerationParams(
            maxTokens: 0,
            reusePromptPrefix: false,
          ),
        )
        .drain<void>();
    final perf = (await engine.getPerformanceContext())!;
    stdout.writeln(
      '${perf.promptEvalTokens} tokens evaluated in ${perf.promptEvalMs} ms.',
    );
  } finally {
    await engine.dispose();
  }
}
