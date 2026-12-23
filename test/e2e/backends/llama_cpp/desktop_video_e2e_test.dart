@Tags(['local-only'])
@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('Gemma 4 consumes equivalent desktop video file and bytes', () async {
    final model = Platform.environment['LLAMADART_VIDEO_MODEL'];
    final projector = Platform.environment['LLAMADART_VIDEO_PROJECTOR'];
    expect(model, isNotEmpty, reason: 'Set LLAMADART_VIDEO_MODEL.');
    expect(projector, isNotEmpty, reason: 'Set LLAMADART_VIDEO_PROJECTOR.');
    final temp = await Directory.systemTemp.createTemp(
      'llamadart_video_smoke_',
    );
    addTearDown(() => temp.delete(recursive: true));
    final clip = File(p.join(temp.path, 'rouge-vidéo.mp4'));
    final encoded = await Process.run('ffmpeg', [
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      'color=c=red:s=320x180:r=12:d=1',
      '-threads',
      '2',
      '-pix_fmt',
      'yuv420p',
      clip.path,
    ]);
    expect(encoded.exitCode, 0, reason: '${encoded.stderr}');

    final engine = LlamaEngine(LlamaBackend());
    addTearDown(engine.dispose);
    await engine.loadModel(
      model!,
      modelParams: const ModelParams(
        gpuLayers: 0,
        contextSize: 4096,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    await engine.loadMultimodalProjector(projector!);
    expect(await engine.supportsVideo, isTrue);

    // Keep the Dart VM's Linux process waiter active during native decoding.
    final otherProcess = Platform.isLinux
        ? await Process.start('sleep', ['300'])
        : null;
    if (otherProcess != null) {
      addTearDown(() async {
        otherProcess.kill();
        await otherProcess.exitCode;
      });
    }

    Future<(int?, String)> describe(LlamaVideoContent video) async {
      final messages = [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            video,
            const LlamaTextContent('What color is shown? Answer in one word.'),
          ],
        ),
      ];
      final template = await engine.chatTemplate(
        messages,
        enableThinking: false,
      );
      final answer = await engine
          .create(
            messages,
            enableThinking: false,
            params: const GenerationParams(maxTokens: 32, temp: 0),
          )
          .text();
      return (template.tokenCount, answer.trim().toLowerCase());
    }

    final fileResult = await describe(
      LlamaVideoContent(path: clip.path, fps: 2),
    );
    expect(fileResult.$1, greaterThan(100));
    expect(fileResult.$2, contains('red'));
    expect(
      await describe(
        LlamaVideoContent(bytes: await clip.readAsBytes(), fps: 2),
      ),
      fileResult,
    );
  }, timeout: const Timeout(Duration(minutes: 5)));
}
