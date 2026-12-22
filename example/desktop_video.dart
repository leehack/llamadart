import 'dart:io';

import 'package:llamadart/llamadart.dart';

Future<void> main(List<String> args) async {
  if (args.length != 3) {
    stderr.writeln(
      'Usage: dart run example/desktop_video.dart '
      '<model.gguf> <mmproj.gguf> <clip.mp4>',
    );
    exitCode = 64;
    return;
  }

  final [model, projector, clip] = args;
  final engine = LlamaEngine(LlamaBackend());
  try {
    await engine.loadModel(
      model,
      modelParams: const ModelParams(
        contextSize: 8192,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    await engine.loadMultimodalProjector(projector);
    final messages = [
      LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [
          LlamaVideoContent(path: clip, maxFrames: 24),
          const LlamaTextContent('Describe what happens in the clip.'),
        ],
      ),
    ];
    stdout.writeln(await engine.create(messages, enableThinking: false).text());
  } on LlamaException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  } finally {
    await engine.dispose();
  }
}
