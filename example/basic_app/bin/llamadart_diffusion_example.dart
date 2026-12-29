import 'dart:io';

import 'package:llamadart/llamadart.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln(
      'Usage: dart run bin/llamadart_diffusion_example.dart '
      '<model.gguf> <instruction>',
    );
    exitCode = 64;
    return;
  }

  final engine = await LlamaEngine.load(
    LlamaModel(ModelSource.path(args.first)),
    params: const ModelParams(
      contextSize: 512,
      batchSize: 512,
      microBatchSize: 512,
    ),
  );
  try {
    final prompt = await engine.chatTemplate([
      LlamaChatMessage.fromText(
        role: LlamaChatRole.user,
        text: args.skip(1).join(' '),
      ),
    ]);
    final updates = engine.generateDiffusion(
      prompt.prompt,
      params: const DiffusionGenerationParams(
        maxTokens: 64,
        steps: 32,
        temp: 0.7,
        topK: 40,
        seed: 42,
      ),
    );
    await for (final update in updates) {
      stderr.writeln('Step ${update.step}/${update.totalSteps}');
      if (update.isFinal) stdout.writeln(update.text);
    }
  } finally {
    await engine.dispose();
  }
}
