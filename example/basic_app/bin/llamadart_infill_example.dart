import 'dart:io';

import 'package:llamadart/llamadart.dart';

/// Streams a fill-in-the-middle completion on a native CPU FIM GGUF.
Future<void> main(List<String> args) async {
  if (args.length != 1) {
    stderr.writeln(
      'Usage: dart run bin/llamadart_infill_example.dart <fim-model.gguf>',
    );
    exitCode = 64;
    return;
  }

  final engine = await LlamaEngine.load(
    LlamaModel(ModelSource.path(args.first)),
    params: const ModelParams(
      preferredBackend: GpuBackend.cpu,
      gpuLayers: 0,
      contextSize: 512,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
    ),
  );
  try {
    if (!(await engine.capabilities).supportsInfill) {
      throw LlamaUnsupportedException(
        'Load a native llama.cpp decoder-only FIM GGUF.',
      );
    }

    await for (final chunk in engine.generateInfill(
      prefix: 'int add(int a, int b) {\n  ',
      suffix: '\n}\n',
      extraContext: const <LlamaInfillContextChunk>[
        LlamaInfillContextChunk(
          filename: 'math_docs.dart',
          text: '/// Returns the sum of two integers.\n',
        ),
      ],
      filename: 'math.dart',
      params: const GenerationParams(maxTokens: 32, temp: 0),
    )) {
      stdout.write(chunk);
    }
    stdout.writeln();
  } finally {
    await engine.dispose();
  }
}
